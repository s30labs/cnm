#####################################################################################################
# File: (CNMControl::MetricDelete.pm)
# Description:
#	Deleting metrics (PROY-CNM-cnm-control-Diseno §3.17, decisions E1 to E9 of 10-dic-2026),
#	shared by the kinds that delete them (metric-def "unused" and "absent"; metric "absent" and
#	the instances that "exact" leaves out; the devices later). As the console (custom_pro
#	onm/inc/Store.php:971-1218, delete_metrics) and the retirement of the engine
#	(crawler/bin/ProvisionLite/Retire.pm):
#
#	- the metric is marked status=3, refresh=1 (E3): cnm-watch deletes its row later, and
#	  deletes again its alerts, its history and its RRD (cnm-watch:497, Crawler/Store.pm:8213
#	  delete_metric_by_id; the RRD at :8332-8333);
#	- out of its views (cfg_views2metrics), and their counter computed again (E7: the console
#	  computes it after deleting the rows and does not change it, REG-CNM-Deuda 4.160);
#	- its open alerts, its history (alerts_store, E4) and alerts_read;
#	- metric2latency, metric2agent and its rows in the work tables of the crawlers
#	  (cnm.work_latency, cnm.work_xagent): workset only inserts the active ones
#	  (Crawler/Store.pm:5155-5220), and the console deletes them (Store.php:1124, :1153);
#	- its rows in the avisos (cfg_notification2device, E5: the console leaves them, 4.165);
#	- its RRD (E2): renamed <file>.removed-AAAAMMDD-HHMMSS (as Retire.pm: nobody writes on it
#	  any more), compressed in backup/rrd/<file>.gz, the copy read again (same length), and
#	  the renamed file deleted after the commit. If anything fails before the commit, the
#	  transaction is undone and the RRD goes back to its name.
#	The rows of the template are the business of the kind (metric-def "unused": all the rows
#	of its subtype, E6; metric "absent": its row with status=1, as the console).
#	SNMP (decision G3 of 14-dic-2026): metric2snmp and cnm.work_snmp, and the alert mon_snmp of
#	the device, as the console (Store.php, the part of metric2snmp) and the engine
#	(Store.pm:8270-8285). metric2snmp keeps the community of the device (ProvisionLite.pm:2995)
#	and it is never written in the copy: db.sql takes it again from devices (INSERT ... SELECT).
#	With SNMPv3 the column keeps the id of the profile (profiles_snmpv3; ProvisionLite.pm:904-911),
#	not a credential, and it is copied as it is (measured in wwcnmprd03, 14-dic-2026: 51 rows,
#	all of them a profile). Any other row that is not the one of its device is an error before
#	deleting anything.
#	Deleting a device (H1 to H10 of 14-dic-2026, 20261209-cnmcontrol-0005): its metrics with this
#	module, and its row first in the same db.sql; backup() takes the ids of the devices that the
#	same db.sql puts back, and does not check that they exist (they do not, until it writes).
# Set Tab=3
#####################################################################################################
package CNMControl::MetricDelete;
$VERSION='0.4';
use strict;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
use IO::Compress::Gzip qw(gzip $GzipError);
use IO::Uncompress::Gunzip qw(gunzip $GunzipError);
use File::Path ();

our $RRD_DIR = '/opt/data/rrd/elements/';		# as the console and Crawler::Store::delete_metric_by_id
my %WORK = (latency=>'cnm.work_latency', xagent=>'cnm.work_xagent', snmp=>'cnm.work_snmp');
my %REL  = (latency=>'metric2latency', xagent=>'metric2agent');

sub _in { my $n=shift; return join(',', ('?') x $n); }
sub _uniq { my %s; return grep { ! $s{$_}++ } @_; }

#----------------------------------------------------------------------------
# collect($dbh, \@id_metric, $rrd_dir) -> \%info: what deleting those metrics takes
#  metrics => [ { id_metric, id_dev, name, type, subtype, file, label, watch, iid, device, rrd, bytes } ]
#  devices, views (ids), alerts, history, avisos (ids), n2d, rrd (files), bytes
#----------------------------------------------------------------------------
sub collect {
my ($dbh,$ids,$dir)=@_;
	$dir = $RRD_DIR if (! defined $dir);
	my %i = (metrics=>[], devices=>[], views=>[], alerts=>0, history=>0, avisos=>[], n2d=>0, rrd=>0, bytes=>0, types=>[]);
	return \%i if (! @$ids);
	my $in = _in(scalar @$ids);
	my $m = $dbh->selectall_arrayref("SELECT m.id_metric,m.id_dev,m.name,m.type,m.subtype,m.file,m.label,m.watch,m.iid,CONCAT(d.name,'.',d.domain) AS device"
												." FROM metrics m LEFT JOIN devices d ON d.id_dev=m.id_dev WHERE m.id_metric IN ($in) ORDER BY m.id_dev,m.name", { Slice=>{} }, @$ids);
	foreach my $x (@$m) {
		$x->{rrd} = (defined $x->{file} && $x->{file} ne '' && -f $dir.$x->{file}) ? $dir.$x->{file} : undef;
		$x->{bytes} = $x->{rrd} ? (-s $x->{rrd}) : 0;
		if ($x->{rrd}) { my @st = stat($x->{rrd}); $x->{mode} = $st[2] & 07777; $x->{uid} = $st[4]; $x->{gid} = $st[5]; }	# to put it back as it was
		if ($x->{rrd}) { $i{rrd}++; $i{bytes} += $x->{bytes}; }
	}
	$i{metrics} = $m;
	$i{devices} = [ sort { $a <=> $b } _uniq(map { $_->{id_dev} } @$m) ];
	$i{types} = [ sort(_uniq(map { $_->{type} } @$m)) ];
	$i{views} = [ map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT DISTINCT id_cfg_view FROM cfg_views2metrics WHERE id_metric IN ($in) ORDER BY id_cfg_view", undef, @$ids) } ];
	my ($w,@b) = _pairs($m);
	# SNMP: the alert mon_snmp of their devices goes too (as the console and the engine)
	$i{snmp_devices} = [ sort { $a <=> $b } _uniq(map { $_->{id_dev} } grep { $_->{type} eq 'snmp' } @$m) ];
	$i{mon_snmp} = 0;
	if (@{$i{snmp_devices}}) {
		($i{mon_snmp}) = $dbh->selectrow_array("SELECT COUNT(*) FROM alerts WHERE mname='mon_snmp' AND id_device IN ("._in(scalar @{$i{snmp_devices}}).")", undef, @{$i{snmp_devices}});
	}
	if ($w) {
		($i{alerts})  = $dbh->selectrow_array("SELECT COUNT(*) FROM alerts WHERE $w", undef, @b);
		($i{history}) = $dbh->selectrow_array("SELECT COUNT(*) FROM alerts_store WHERE $w", undef, @b);
		(my $wn = $w) =~ s/id_device/n.id_device/g; $wn =~ s/mname/n.mname/g;
		my $r = $dbh->selectall_arrayref("SELECT n.id_cfg_notification,COUNT(*) FROM cfg_notification2device n WHERE $wn GROUP BY n.id_cfg_notification ORDER BY n.id_cfg_notification", undef, @b);
		$i{avisos} = [ map { $_->[0] } @$r ]; $i{n2d} = 0; $i{n2d} += $_->[1] foreach (@$r);
	}
	return \%i;
}

# (id_device=? AND mname=?) OR ... for the metrics, and its values
sub _pairs {
my $m=shift;
	return () if (! @$m);
	return (join(' OR ', ('(id_device=? AND mname=?)') x @$m), map { ($_->{id_dev}, $_->{name}) } @$m);
}

# The words of the plan: "N metricas de M equipos (RRD: K, X MB; ...)"
sub text {
my $i=shift;
	my $pl = sub { my ($n,$s,$p)=@_; return "$n ".($n == 1 ? $s : $p); };
	my $mb = sprintf('%.1f MB', $i->{bytes}/1048576);
	return $pl->(scalar @{$i->{metrics}},'metrica','metricas')." de ".$pl->(scalar @{$i->{devices}},'equipo','equipos')
		  ." con sus RRD (".$pl->($i->{rrd},'fichero','ficheros').", $mb; se copian comprimidos), "
		  .$pl->($i->{alerts},'alerta abierta','alertas abiertas')." y ".$pl->($i->{history},'alerta','alertas')." del historico, "
		  ."sus filas en ".$pl->(scalar @{$i->{avisos}},'aviso','avisos').(@{$i->{avisos}} ? " (".join(', ', @{$i->{avisos}})."; ".$pl->($i->{n2d},'fila','filas').")" : '')
		  ." y en ".$pl->(scalar @{$i->{views}},'vista','vistas')
		  .(@{$i->{snmp_devices} || []} ? '; y la alerta mon_snmp de su equipo ('.($i->{mon_snmp} ? 'hay '.$pl->($i->{mon_snmp},'abierta','abiertas') : 'no hay ninguna abierta').')' : '');
}

#----------------------------------------------------------------------------
# backup($dbh, \%info, $dir, \%gone, \%restored) -> { sql => [...], alerts => [...], guards => [...], manifest => [...], leeme => [...] }
# \%restored: the devices (id_dev) that the same db.sql inserts before these rows
# The rows deleted, with their ids (the metrics with the values they have now: status 0); the
# open alerts only as a record (as the monitors, decision B of 9-dic-2026); the counter of the
# views computed again; and what db.sql checks before writing (decision C)
#----------------------------------------------------------------------------
sub backup {
my ($dbh,$i,$dir,$gone,$restored)=@_;		# $gone: the avisos that the same action deletes (they are not checked to be there)
	$dir = $RRD_DIR if (! defined $dir);
	my @ids = map { $_->{id_metric} } @{$i->{metrics}};
	my (@sql,@al,@g,@man);
	return { sql=>[], alerts=>[], guards=>[], manifest=>[], leeme=>[], rrd_restore=>[] } if (! @ids);
	my $idl = join(',', map { int } @ids);
	my ($w,@b) = _pairs($i->{metrics});
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'metrics', "id_metric IN ($idl)") };
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'cfg_views2metrics', "id_metric IN ($idl)") };
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'alerts_store', $w, @b) };
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'alerts_read', "id_metric IN ($idl)") };
	foreach my $t (sort values %REL) { push @sql, @{ CNMControl::Core::sql_rows($dbh, $t, "id_metric IN ($idl)") }; }
	(my $wn = $w) =~ s/^/(/; $wn .= ')';
	# The rows of the avisos that the same action deletes go with their aviso (not twice)
	my @gn = sort { $a <=> $b } grep { ($gone || {})->{$_} } @{$i->{avisos}};
	$wn .= ' AND id_cfg_notification NOT IN ('.join(',', map { int } @gn).')' if (@gn);
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'cfg_notification2device', $wn, @b) };
	push @al, @{ CNMControl::Core::sql_rows($dbh, 'alerts', $w, @b) };
	if (@{$i->{snmp_devices} || []}) {
		my ($s,$g,$e) = _snmp_rows($dbh, [ grep { $_->{type} eq 'snmp' } @{$i->{metrics}} ], $restored);
		return { error=>$e } if ($e);
		push @sql, @$s; push @g, @$g;
		push @al, @{ CNMControl::Core::sql_rows($dbh, 'alerts', "mname='mon_snmp' AND id_device IN (".join(',', map { int } @{$i->{snmp_devices}}).")") };
	}
	if (@{$i->{views}}) {
		my $vl = join(',', map { int } @{$i->{views}});
		push @sql, "UPDATE cfg_views v SET nmetrics=(SELECT count(DISTINCT a.id_metric) FROM cfg_views2metrics a,devices b WHERE a.id_device=b.id_dev AND a.id_cfg_view=v.id_cfg_view) WHERE v.id_cfg_view IN ($vl);";
		push @g, { sql=>"SELECT COUNT(*) FROM cfg_views WHERE id_cfg_view IN ($vl)", want=>scalar(@{$i->{views}}), msg=>"alguna de sus vistas ya no existe" };
	}
	push @g, { sql=>"SELECT COUNT(*) FROM metrics WHERE id_metric IN ($idl)", want=>0,
				  msg=>"alguna metrica sigue en metrics (cnm-watch la quita en un minuto) o tiene su id" };
	my @pairs = map { '('.int($_->{id_dev}).','.$dbh->quote($_->{name}).')' } @{$i->{metrics}};
	push @g, { sql=>"SELECT COUNT(*) FROM metrics WHERE (id_dev,name) IN (".join(',', @pairs).")", want=>0, msg=>"alguna metrica se ha vuelto a crear en su equipo" };
	my @keep = grep { ! ($gone || {})->{$_} } @{$i->{avisos}};
	if (@keep) {
		push @g, { sql=>"SELECT COUNT(*) FROM cfg_notifications WHERE id_cfg_notification IN (".join(',', map { int } @keep).")",
					  want=>scalar(@keep), msg=>"alguno de sus avisos ya no existe" };
	}
	foreach my $x (@{$i->{metrics}}) {
		push @man, { id_metric=>$x->{id_metric}+0, id_dev=>$x->{id_dev}+0, device=>$x->{device}, type=>$x->{type}, subtype=>$x->{subtype},
						 name=>$x->{name}, iid=>$x->{iid}, label=>$x->{label}, watch=>$x->{watch},
						 rrd=>(defined $x->{file} && $x->{file} ne '') ? $dir.$x->{file} : undef, rrd_bytes=>$x->{bytes}+0,
						 rrd_copy=>$x->{rrd} ? "rrd/$x->{file}.gz" : undef,
						 ($x->{rrd} ? (rrd_mode=>sprintf('%04o', $x->{mode}), rrd_owner=>"$x->{uid}:$x->{gid}") : ()) };
	}
	# restaurar-rrd.sh: one line per RRD, with its owner and its mode as they were (in 0001 the
	# loop of LEEME.txt only put the owner: 644 instead of 666, measured 11-dic-2026)
	my @rs = ();
	foreach my $x (grep { $_->{rrd} } @{$i->{metrics}}) {
		my $d = $dir.$x->{file}; my $g = "rrd/$x->{file}.gz";
		return { error=>"ruta de RRD que no se puede escribir en un script: $d" } if ("$d$g" =~ /['\x00-\x1f]/);
		push @rs, sprintf("d='%s'; if [ -e \"\$d\" ] || [ -L \"\$d\" ]; then echo \"EXISTE \$d\"; F=1; else gunzip -c '%s' > \"\$d\" && chown %d:%d \"\$d\" && chmod %04o \"\$d\" && echo \"OK \$d\" || { echo \"ERROR \$d\"; F=1; }; fi",
								$d, $g, $x->{uid}, $x->{gid}, $x->{mode});
	}
	my @lee = ('Metricas: despues de mysql onm < db.sql, sus RRD: sh restaurar-rrd.sh (desde cualquier sitio; con su dueno y sus permisos; no pisa ninguno que ya exista; rc=1 si alguno no se ha puesto)',
				  'Metricas: alertas.sql son sus alertas abiertas, solo como registro: NO se aplica.');
	return { sql=>\@sql, alerts=>\@al, guards=>\@g, manifest=>\@man, leeme=>\@lee, rrd_restore=>\@rs };
}

#----------------------------------------------------------------------------
# _snmp_rows($dbh, \@metrics, \%restored) -> (\@sql, \@guards, $error): metric2snmp of SNMP metrics, to put
# back without writing the community (G3): with v1 or v2 it is the one of its device and db.sql
# takes it from devices; with v3 it is the id of a profile and it is copied. A row that is
# neither, an error: nothing is deleted
#----------------------------------------------------------------------------
sub _snmp_rows {
my ($dbh,$m,$restored)=@_;
	my (@s,@g,%dev);
	return (\@s,\@g,undef) if (! @$m);
	my %by = map { $_->{id_metric} => $_ } @$m;
	my $rows = $dbh->selectall_arrayref("SELECT s.*, d.community AS cnmctl_dcom, d.version AS cnmctl_dver FROM metric2snmp s JOIN metrics m ON m.id_metric=s.id_metric"
													." LEFT JOIN devices d ON d.id_dev=m.id_dev WHERE s.id_metric IN ("._in(scalar @$m).") ORDER BY s.id_metric", { Slice=>{} }, map { $_->{id_metric} } @$m);
	foreach my $r (@$rows) {
		my ($dc,$dv) = (delete $r->{cnmctl_dcom}, delete $r->{cnmctl_dver});
		my $x = $by{$r->{id_metric}};
		my @c = sort keys %$r;
		my $v = sub { my $k=shift; return defined $r->{$k} ? $dbh->quote($r->{$k}) : 'NULL'; };
		if ((defined $r->{version}) && ($r->{version} eq '3')) {
			return (undef,undef,"metric2snmp de $x->{name} (id_metric $x->{id_metric}): con SNMPv3 la community tiene que ser el id de un perfil, y no es un numero: no se borra nada")
				if ((! defined $r->{community}) || ($r->{community} !~ /^\d+$/));
			push @s, "INSERT INTO metric2snmp (".join(',', map { "`$_`" } @c).") VALUES (".join(',', map { $v->($_) } @c).");";
			next;
		}
		if ((! defined $dc) || (! defined $r->{community}) || ($r->{community} ne $dc) || ((($r->{version} // '') ne ($dv // '')))) {
			return (undef,undef,"metric2snmp de $x->{name} (id_metric $x->{id_metric}) no tiene la community o la version de su equipo: no se copia la community y no se puede restaurar: no se borra nada");
		}
		push @s, "INSERT INTO metric2snmp (".join(',', map { "`$_`" } @c).") SELECT ".join(',', map { $_ eq 'community' ? 'd.community' : $v->($_) } @c)
				  ." FROM devices d WHERE d.id_dev=".int($x->{id_dev}).";";
		$dev{$x->{id_dev}}=1;
	}
	# A device that the same db.sql puts back does not exist yet when the checks run
	my @d = sort { $a <=> $b } grep { ! ($restored || {})->{$_} } keys %dev;
	push @g, { sql=>"SELECT COUNT(*) FROM devices WHERE id_dev IN (".join(',', @d).")", want=>scalar(@d), msg=>"alguno de sus equipos ya no existe (la community se toma de el)" } if (@d);
	return (\@s,\@g,undef);
}

#----------------------------------------------------------------------------
# rrd_away($info, $backup_dir, $stamp) -> (\@moved, $error): before the transaction writes.
# Each RRD renamed to .removed-<stamp> and, with a copy ($backup_dir), compressed in
# $backup_dir/rrd/<file>.gz and read again. An error: the ones renamed go back (rrd_back)
#----------------------------------------------------------------------------
sub rrd_away {
my ($i,$bk,$stamp)=@_;
	my @mv=();
	foreach my $x (grep { $_->{rrd} } @{$i->{metrics}}) {
		my $src = $x->{rrd}; my $dst = "$src.removed-$stamp";
		if (-e $dst || -l $dst) { rrd_back(\@mv); return (undef, "$dst ya existe"); }
		if (! rename($src,$dst)) { my $e="$!"; rrd_back(\@mv); return (undef, "no se puede apartar $src ($e)"); }
		push @mv, [ $src, $dst ];
		next if (! defined $bk);
		my $gz = "$bk/rrd/$x->{file}.gz";
		(my $gd = $gz) =~ s{/[^/]+$}{};
		my $err = _mkdirs("$bk/rrd", $gd);
		if (! $err) {
			my $old = umask(077);
			if (! sysopen(my $fh, $gz, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600)) { $err = "no se puede crear $gz ($!)"; }
			else {
				binmode($fh);
				gzip($dst => $fh, BinModeIn=>1) or $err = "no se puede comprimir $dst ($GzipError)";
				close($fh) or $err ||= "no se puede escribir $gz ($!)";
			}
			umask($old);
		}
		if (! $err) {
			my $out = '';
			if (! gunzip($gz => \$out)) { $err = "la copia $gz no se puede leer ($GunzipError)"; }
			elsif (length($out) != (-s $dst)) { $err = "la copia $gz no tiene el tamano del RRD (".length($out)." y ".(-s $dst).")"; }
		}
		if ($err) { rrd_back(\@mv); return (undef, $err); }
	}
	return (\@mv, undef);
}

# Every directory of the copy, only for its user, new or already ours
sub _mkdirs {
my ($base,$d)=@_;
	my @p = ($base); my $rest = substr($d, length($base));
	foreach my $s (grep { $_ ne '' } split(m{/}, $rest)) { push @p, "$p[-1]/$s"; }
	foreach my $p (@p) {
		next if (-d $p && ! -l $p);
		return "$p no es un directorio" if (-e $p || -l $p);
		mkdir($p, 0700) or return "no se puede crear $p ($!)";
		chmod(0700, $p);
	}
	return '';
}

sub rrd_back { my $mv=shift; rename($_->[1], $_->[0]) foreach (reverse @$mv); }
sub rrd_done { my $mv=shift; my @e=(); foreach (@$mv) { unlink($_->[1]) or push @e, "no se puede borrar $_->[1] ($!)"; } return \@e; }

#----------------------------------------------------------------------------
# delete_rows($ctx, \%info): inside the transaction of the kind. The metrics marked status=3
# (cnm-watch deletes them), and the rest, as the console
#----------------------------------------------------------------------------
sub delete_rows {
my ($ctx,$i)=@_;
	my $dbh = $ctx->{dbh};
	my @ids = map { $_->{id_metric} } @{$i->{metrics}};
	return if (! @ids);
	my $in = _in(scalar @ids);
	$dbh->do("UPDATE metrics SET status=3, refresh=1 WHERE id_metric IN ($in)", undef, @ids);
	$dbh->do("DELETE FROM cfg_views2metrics WHERE id_metric IN ($in)", undef, @ids);
	$dbh->do("DELETE FROM alerts_read WHERE id_metric IN ($in)", undef, @ids);
	$dbh->do("DELETE FROM $_ WHERE id_metric IN ($in)", undef, @ids) foreach (sort values %REL);
	$dbh->do("DELETE FROM metric2snmp WHERE id_metric IN ($in)", undef, @ids) if (@{$i->{snmp_devices} || []});
	foreach my $d (@{$i->{snmp_devices} || []}) { $dbh->do("DELETE FROM alerts WHERE id_device=? AND mname='mon_snmp'", undef, $d); }
	my ($w,@b) = _pairs($i->{metrics});
	$dbh->do("DELETE FROM alerts WHERE $w", undef, @b);
	$dbh->do("DELETE FROM alerts_store WHERE $w", undef, @b);
	$dbh->do("DELETE FROM cfg_notification2device WHERE $w", undef, @b);
	foreach my $x (@{$i->{metrics}}) {
		my $t = $WORK{$x->{type}} or next;
		$dbh->do("DELETE FROM $t WHERE cid=? AND id_dev=? AND mname=?", undef, $ctx->{cid}, $x->{id_dev}, $x->{name});
	}
	foreach my $v (@{$i->{views}}) {
		my ($n) = $dbh->selectrow_array("SELECT count(DISTINCT a.id_metric) FROM cfg_views2metrics a,devices b WHERE a.id_device=b.id_dev AND a.id_cfg_view=?", undef, $v);
		$dbh->do("UPDATE cfg_views SET nmetrics=? WHERE id_cfg_view=?", undef, $n, $v);
	}
}

# The types this module knows how to delete
sub supported { my $t=shift; return exists $WORK{$t}; }

1;
