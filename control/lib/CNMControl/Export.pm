#####################################################################################################
# File: (CNMControl::Export.pm)
# Description:
#	A device as cnm-control can write it (decisions of 30-nov-2026; cnm-docs,
#	PROY-CNM-cnm-control-Diseno §4.5):
#	  export        the state of the device, as it is: a -f file that, applied to the same
#	                device, changes nothing
#	  new profile   a profile with {name}, {domain} and {ip}, to give other devices the same
#	                configuration with an inventory
#	What goes: type, critic, status, user fields, organizational profiles (Global is implicit),
#	and the metrics that its template has active (prov_template_metrics2iid, status 0), with
#	their monitor: latency, SNMP and xagent without instances (cfg=1, iptab=1; the rest of
#	xagent with a warning, as plan rejects them, PROY-CNM-cnm-control-Diseno §3.12). Not geodata, nor the views (decision of 30-nov-2026), nor what the engine
#	fills (sysloc, sysdesc, mac).
#	The community is never written (decision of 30-nov-2026): the export leaves SNMP out
#	unless the version is 0, or 3 with the name of its profile, that is not a secret (V6,
#	PROY-CNM-cnm-control-Diseno §3.13); the profile never has it, and the inventory gives version and
#	community (their columns need no parameter, CNMControl::Profile).
#	Instances (SNMP cfg 2): always by key, one resource per monitor ({"all": true} would
#	activate in another device what this one does not have). An instance whose key is empty,
#	or shared with another instance of the same subtype, cannot be copied by identity: left
#	out, with a warning. The title of an instance that carries its key gets {instance} in
#	its place; instances with the same monitor and the same title (as a template) go in one
#	resource. A title that does not carry its key goes as it is, in a resource of that one
#	instance (decisions of 30-nov-2026, PROY-CNM-cnm-control-Diseno §4.6). In the profile,
#	a title gets {name}.{domain}, {ip} and {name} instead of the ones of the device, and stays
#	as it is (with a warning) when the name is inside another word.
#	snapshot() reads the database; build() is pure.
# Set Tab=3
#####################################################################################################
package CNMControl::Export;
$VERSION='0.23';
use strict;
use CNMControl::Instances;
use CNMControl::Kind::Metric;
use CNMControl::Kind::Field ();
use JSON;

#----------------------------------------------------------------------------
# snapshot($ctx, $device) -> ($snap, $error): what build() needs of a device (name.domain or IP)
#----------------------------------------------------------------------------
sub snapshot {
my ($ctx,$ref)=@_;
	my $dbh = $ctx->{dbh};
	my $ids = CNMControl::Kind::Metric::_dev_ids($dbh, $ref, undef);
	return (undef, "no hay ningun dispositivo '$ref'") if (! @$ids);
	return (undef, "hay ".scalar(@$ids)." dispositivos que responden a '$ref'") if (@$ids > 1);
	my $id = $ids->[0];
	my $d = $dbh->selectrow_hashref("SELECT id_dev,name,domain,ip,type,critic,status,version FROM devices WHERE id_dev=?", undef, $id);
	# SNMPv3: the name of its profile, that is not a secret (V6); never the profile itself
	($d->{v3profile}) = $dbh->selectrow_array("SELECT p.profile_name FROM devices d JOIN profiles_snmpv3 p ON p.id_profile=d.community WHERE d.id_dev=?", undef, $id)
		if (defined $d->{version} && ($d->{version} eq '3'));
	# User fields: columnaN of devices_custom_data, N = devices_custom_types.id
	my %col = map { ('columna'.$_->[0]) => $_->[1] } @{ $dbh->selectall_arrayref("SELECT id,descr FROM devices_custom_types") };
	my %list = map { ('columna'.$_->[0]) => 1 } @{ $dbh->selectall_arrayref("SELECT id FROM devices_custom_types WHERE tipo=3") };
	my $cd = $dbh->selectrow_hashref("SELECT * FROM devices_custom_data WHERE id_dev=?", undef, $id) || {};
	my %f = map { $col{$_} => $cd->{$_} } grep { exists $col{$_} && defined $cd->{$_} && ($cd->{$_} ne '') && ($cd->{$_} ne '-') } keys %$cd;
	# A list field: its list of texts (CNMControl::Kind::Field); one that is not a list stays as text
	my @fw=();
	foreach my $c (grep { $list{$_} && exists $f{$col{$_}} } keys %col) {
		my $l = CNMControl::Kind::Field::list_decode($f{$col{$c}});
		if ($l) { $f{$col{$c}} = $l; } else { push @fw, "el campo de lista '$col{$c}' no tiene una lista JSON de textos: se exporta como texto"; }
		delete $f{$col{$c}} if ($l && ! @$l);
	}
	my $org = $dbh->selectcol_arrayref("SELECT o.descr FROM cfg_devices2organizational_profile d JOIN cfg_organizational_profile o ON o.id_cfg_op=d.id_cfg_op WHERE d.id_dev=?", undef, $id) || [];
	my $rows = $dbh->selectall_arrayref("SELECT t.type,t.subtype,i.iid,i.label,i.status,i.watch,i.mname FROM prov_template_metrics t JOIN prov_template_metrics2iid i ON i.id_template_metric=t.id_template_metric WHERE t.id_dev=?",
					{ Slice=>{} }, $id);
	my %cl = map { $_->[0] => $_->[1] } @{ $dbh->selectall_arrayref("SELECT name,c_label FROM metrics WHERE id_dev=? AND c_label IS NOT NULL AND c_label<>''", undef, $id) };
	return ({ dev=>$d, fields=>\%f, fields_warn=>\@fw, org=>[ sort grep { lc($_) ne 'global' } @$org ], rows=>$rows, c_label=>\%cl,
				 cat=>CNMControl::Kind::Metric->catalog($ctx) }, undef);
}

sub _iid_cmp { my ($a,$b)=@_; return (($a =~ /^\d+$/) && ($b =~ /^\d+$/)) ? ($a <=> $b) : ($a cmp $b); }

#----------------------------------------------------------------------------
# label_template($label, \%dev) -> ($template, $warning): the title of the device as a
# template of the profile
#----------------------------------------------------------------------------
sub label_template {
my ($l,$d)=@_;
	return (undef, "el titulo \"$l\" lleva llaves, que en un perfil son parametros: no se copia") if ($l =~ /[{}]/);
	my $t = $l;
	$t =~ s/\Q$d->{name}.$d->{domain}\E/{name}.{domain}/g if (defined $d->{domain} && ($d->{domain} ne ''));
	$t =~ s/(?<![\d.])\Q$d->{ip}\E(?!\d)(?!\.\d)/{ip}/g;
	$t =~ s/(?<![\w\-.])\Q$d->{name}\E(?![\w\-])/{name}/g;
	my $rest = $t; $rest =~ s/\{name\}//g;
	return ($t, "el titulo \"$l\" lleva '$d->{name}' dentro de otra palabra o con otras mayusculas: esa parte se deja como esta")
		if ($rest =~ /\Q$d->{name}\E/i);
	return ($t, undef);
}

#----------------------------------------------------------------------------
# build($snap, \%rules, $profile) -> (\@resources, \@warnings)
#----------------------------------------------------------------------------
sub build {
my ($s,$rules,$profile)=@_;
my (@res,@warn);
	my $d = $s->{dev};
	push @warn, @{$s->{fields_warn} || []};
	my $dref = $profile ? '{name}.{domain}' : "$d->{name}.$d->{domain}";
	my %dev = $profile ? (kind=>'device', name=>'{name}', domain=>'{domain}', ip=>'{ip}') : (kind=>'device', name=>$d->{name}, domain=>$d->{domain}, ip=>$d->{ip});
	$dev{type} = $d->{type} if (defined $d->{type} && ($d->{type} ne ''));
	$dev{critic} = "$d->{critic}" if (defined $d->{critic} && ($d->{critic} ne ''));
	$dev{status} = "$d->{status}" if (defined $d->{status} && ($d->{status} ne ''));
	$dev{fields} = { %{$s->{fields}} } if (%{$s->{fields}});
	$dev{org_profiles} = [ @{$s->{org}} ] if (@{$s->{org}});
	my $v = (defined $d->{version} && ($d->{version} ne '')) ? "$d->{version}" : '0';
	if (($v eq '3') && defined $d->{v3profile}) { $dev{snmp} = { version=>3, profile=>$d->{v3profile} }; }
	elsif ($v eq '3') { push @warn, "SNMP version 3 con un perfil que no existe: no se exporta"; }
	if ($profile) {
		push @warn, "el origen tiene SNMP version $v: la community no se escribe nunca; el inventario tiene que dar las columnas version y community" if (($v ne '0') && ($v ne '3'));
		push @warn, "el origen tiene status $d->{status}: el perfil lo pone en los equipos a los que se aplique" if ($dev{status} && ($dev{status} ne '0'));
	}
	elsif ($v eq '0') { $dev{snmp} = { version=>0 }; }
	elsif ($v ne '3') { push @warn, "SNMP (version $v) no se exporta: la community no se escribe nunca"; }
	push @res, \%dev;

	my %by=(); push @{$by{$_->{subtype}}}, $_ foreach (@{$s->{rows}||[]});
	foreach my $sub (sort keys %by) {
		my @act = sort { _iid_cmp($a->{iid},$b->{iid}) } grep { "$_->{status}" eq '0' } @{$by{$sub}};
		next if (! @act);
		my $cat = $s->{cat}{$sub};
		my $type = $act[0]{type} || '';
		# xagent: the ones that cnm-control provisions (cfg=1, iptab=1, §3.12), as one metric
		# with its monitor and its title; by the catalog, not by the type of the template row
		if ($cat && ($cat->{type} eq 'xagent')) {
			my $cf = $cat->{cfg} // ''; my $ip = $cat->{iptab} // '';
			if ("$ip" ne '1') { push @warn, "$sub (xagent): no se exporta, no se asocia a dispositivos (iptab=$ip)"; next; }
			if ("$cf" eq '2') { push @warn, "$sub (xagent): no se exporta, tiene instancias (cfg=2)"; next; }
			if ("$cf" ne '1') { push @warn, "$sub (xagent): no se exporta, no se provisiona (cfg=$cf)"; next; }
		}
		elsif ((! $cat) || (($type ne 'latency') && ($type ne 'snmp'))) {
			push @warn, "$sub ($type): no se exporta (solo latencia, SNMP y xagent cfg=1)";
			next;
		}
		if ($cat->{instances}) {
			my (undef,$has) = CNMControl::Instances::key($sub,'',$rules);
			my %n=();
			$_->{key} = (CNMControl::Instances::key($sub, CNMControl::Instances::text($_->{label},$cat->{descr}), $rules))[0] foreach (@{$by{$sub}});
			$n{$_->{key}}++ foreach (@{$by{$sub}});
			# Groups: same monitor and same title (a template with {instance}); a title that does
			# not carry the key of its instance is a group of its own
			my %g=(); my @order=(); my $solo=0;
			foreach my $i (@act) {
				if ($i->{key} eq '') { push @warn, "$sub: la instancia iid $i->{iid} (\"$i->{label}\") no tiene texto: no se puede copiar por clave"; next; }
				if ($n{$i->{key}} > 1) { push @warn, "$sub: la clave '$i->{key}' corresponde a $n{$i->{key}} instancias del origen: no se copia por clave (iid $i->{iid})"; next; }
				my $w = (defined $i->{watch} && ($i->{watch} ne '') && ($i->{watch} ne '0')) ? $i->{watch} : '';
				my ($t,$own) = (undef,0);
				if (defined (my $cl = $s->{c_label}{$i->{mname}})) {
					if ($profile) {
						my ($tt,$tw) = label_template($cl, $d);
						push @warn, "$sub '$i->{key}': $tw" if ($tw);
						$cl = $tt;
					}
					elsif ($cl =~ /[{}]/) { push @warn, "$sub '$i->{key}': el titulo \"$cl\" lleva llaves: no se copia"; $cl = undef; }
					if (defined $cl) {
						($t = $cl) =~ s/(?<![\w.\/\\:-])\Q$i->{key}\E(?![\w.\/\\:-])/{instance}/g;
						$own = ($t eq $cl) ? 1 : 0;
					}
				}
				my $gk = $own ? "solo\0".($solo++) : "$w\0".(defined $t ? $t : '');
				if (! $g{$gk}) { push @order, $gk; $g{$gk} = { watch=>$w, c_label=>$t, keys=>[] }; }
				push @{$g{$gk}{keys}}, $i->{key};
			}
			push @warn, "$sub no tiene regla de identidad: la clave es el texto entero de la instancia" if ((! $has) && %g);
			foreach my $gk (@order) {
				my $x = $g{$gk};
				push @res, { kind=>'metric', device=>$dref, subtype=>$sub, instances=>{ key=>$x->{keys} }, ($x->{watch} ne '' ? (watch=>$x->{watch}) : ()),
								 (defined $x->{c_label} ? (c_label=>$x->{c_label}) : ()) };
			}
			next;
		}
		my $i = $act[0];
		my %m = (kind=>'metric', device=>$dref, subtype=>$sub);
		$m{watch} = $i->{watch} if (defined $i->{watch} && ($i->{watch} ne '') && ($i->{watch} ne '0'));
		my $cl = $s->{c_label}{$i->{mname}};
		if (defined $cl) {
			if (! $profile) { $m{c_label} = $cl; }
			else {
				my ($t,$w) = label_template($cl, $d);
				push @warn, "$sub: $w" if ($w);
				$m{c_label} = $t if (defined $t);
			}
		}
		push @res, \%m;
	}
	return (\@res, \@warn);
}

#----------------------------------------------------------------------------
# profile($snap, \@resources) -> the profile around the resources of build(..., 1)
#----------------------------------------------------------------------------
sub profile {
my ($s,$res,$when)=@_;
	my $d = $s->{dev};
	my $v = (defined $d->{version} && ($d->{version} ne '')) ? "$d->{version}" : '0';
	return {
		version => 1,
		descr => "Generado por cnm-control new profile desde $d->{name}.$d->{domain} ($d->{ip})".($when ? " el $when" : '')
				  .". Inventario: name;ip y, si hace falta, domain".((($v ne '0') && ($v ne '3')) ? ", version y community (el origen tiene SNMP version $v)" : '')
				  .". Comprobarlo con plan antes de usarlo en bloque",
		parameters => {
			name   => { required=>JSON::true(), descr=>'nombre del dispositivo' },
			ip     => { required=>JSON::true(), descr=>'IP del dispositivo' },
			domain => ((defined $d->{domain} && ($d->{domain} ne '')) ? { default=>$d->{domain}, descr=>'dominio' } : { required=>JSON::true(), descr=>'dominio' }),
		},
		resources => $res,
	};
}

1;
