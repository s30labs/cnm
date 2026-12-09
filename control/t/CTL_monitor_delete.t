#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of deleting a monitor (0062; PROY-CNM-cnm-control-Diseno §3.17, 9-dic-2026):
# { "kind": "monitor", "monitor": <id>, "cause": <its cause>, "state": "absent" }.
# As the console (mod_monitor_layout.php:354-535; mod_Configure.sql:1950-1966): it leaves its
# metrics and template rows (watch='0'), its open alerts are deleted without history, its
# documentation, its avisos (all their tables) and the monitor; then workset of its devices.
# The copy (B8) puts it all back: db.sql is applied here to a copy of the tables and compared.
#
#   cd /opt/cnm/control && perl t/CTL_monitor_delete.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Storable;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(validate_state make_plan apply_plan);
use CNMControl::Kind::Monitor;
use CNMControl::Kind::Metric;
use CNMControl::Kind::AlertResponse;
use CNMControl::Limits;

#--- A database of the tables the delete touches ------------------------------------
package FakeMD;
my %PK = (alert_type=>'id_alert_type', tips=>'id_tip', alerts=>'id_alert', metrics=>'id_metric', prov_template_metrics2iid=>'id_tm2iid',
			 prov_template_metrics=>'id_template_metric', cfg_notifications=>'id_cfg_notification', cfg_notification2device=>'id_n2d',
			 cfg_notification2transport=>'id_n2t', cfg_notification2app=>'id_n2a', notifications=>'id_notification');
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub quote { my ($s,$v)=@_; $v =~ s/'/''/g; return "'$v'"; }
sub _rows { my ($s,$tb)=@_; return $s->{t}{$tb} ||= []; }
sub _in { my ($q,$b)=@_; my %i = map { $_=>1 } @$b; return \%i; }
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my $slice = $attr && $attr->{Slice};
	my @r;
	if ($q =~ /^SELECT id_alert_type,monitor,cause,mname FROM alert_type WHERE monitor IN \([?,]+\)$/) { my $i=_in($q,\@b);
		@r = map { +{ id_alert_type=>$_->{id_alert_type}, monitor=>$_->{monitor}, cause=>$_->{cause}, mname=>$_->{mname} } } grep { $i->{$_->{monitor}} } @{$t->{alert_type}}; }
	elsif ($q =~ /^SELECT watch,id_metric,id_dev FROM metrics WHERE watch IN \([?,]+\)$/) { my $i=_in($q,\@b);
		@r = map { [ $_->{watch}, $_->{id_metric}, $_->{id_dev} ] } grep { $i->{$_->{watch}} } @{$t->{metrics}}; }
	elsif ($q =~ /^SELECT c\.watch,c\.id_tm2iid,b\.id_dev FROM prov_template_metrics2iid c JOIN prov_template_metrics b ON b\.id_template_metric=c\.id_template_metric WHERE c\.watch IN \([?,]+\)$/) { my $i=_in($q,\@b);
		foreach my $c (grep { $i->{$_->{watch}} } @{$t->{prov_template_metrics2iid}}) {
			my ($b) = grep { $_->{id_template_metric}==$c->{id_template_metric} } @{$t->{prov_template_metrics}};
			push @r, [ $c->{watch}, $c->{id_tm2iid}, $b->{id_dev} ] if ($b);
		} }
	elsif ($q =~ /^SELECT watch,COUNT\(\*\) FROM alerts WHERE watch IN \([?,]+\) GROUP BY watch$/) { my $i=_in($q,\@b); my %n;
		$n{$_->{watch}}++ foreach (grep { $i->{$_->{watch}} } @{$t->{alerts}}); @r = map { [ $_, $n{$_} ] } sort keys %n; }
	elsif ($q =~ /^SELECT monitor,id_cfg_notification,name,id_alert_type FROM cfg_notifications WHERE monitor IN \(([?,]+)\)( OR id_alert_type IN \(([?,]+)\))? ORDER BY id_cfg_notification$/) {
		my ($nm,$ni)=(($1=~tr/?//),(defined $3 ? ($3=~tr/?//) : 0)); my %m=map{$_=>1} splice(@b,0,$nm); my %i=map{$_=>1} splice(@b,0,$ni);
		@r = map { [ $_->{monitor}, $_->{id_cfg_notification}, $_->{name}, $_->{id_alert_type} ] } sort { $a->{id_cfg_notification} <=> $b->{id_cfg_notification} }
			  grep { $m{$_->{monitor}} || $i{$_->{id_alert_type}} } @{$t->{cfg_notifications}}; }
	elsif ($q =~ /^SELECT id_cfg_notification,COUNT\(\*\) FROM (\w+) WHERE id_cfg_notification IN \([?,]+\) GROUP BY id_cfg_notification$/) { my $tb=$1; my $i=_in($q,\@b); my %n;
		$n{$_->{id_cfg_notification}}++ foreach (grep { $i->{$_->{id_cfg_notification}} } @{_rows($s,$tb)}); @r = map { [ $_, $n{$_} ] } sort keys %n; }
	elsif ($q =~ /^SELECT \* FROM (\w+) WHERE (\w+)=\?( AND tip_type='id_alert_type')?$/) { my ($tb,$col,$tip)=($1,$2,$3);
		@r = map { +{ %$_ } } grep { ("$_->{$col}" eq "$b[0]") && ((! $tip) || ($_->{tip_type} eq 'id_alert_type')) } @{_rows($s,$tb)}; }
	elsif ($q eq 'SELECT id_cfg_notification FROM cfg_notifications WHERE monitor=? OR id_alert_type=? FOR UPDATE') {
		@r = map { [ $_->{id_cfg_notification} ] } sort { $a->{id_cfg_notification} <=> $b->{id_cfg_notification} } grep { $_->{monitor} eq $b[0] || $_->{id_alert_type} == $b[1] } @{$t->{cfg_notifications}}; }
	elsif ($q =~ /^SELECT id_cfg_notification FROM cfg_notifications WHERE monitor=\? ORDER BY id_cfg_notification$/) {
		@r = map { [ $_->{id_cfg_notification} ] } sort { $a->{id_cfg_notification} <=> $b->{id_cfg_notification} } grep { $_->{monitor} eq $b[0] } @{$t->{cfg_notifications}}; }
	elsif ($q =~ /^SELECT (id_metric|id_tm2iid) FROM (metrics|prov_template_metrics2iid) WHERE watch=\? ORDER BY \1$/) { my ($c,$tb)=($1,$2);
		@r = map { [ $_->{$c} ] } sort { $a->{$c} <=> $b->{$c} } grep { $_->{watch} eq $b[0] } @{$t->{$tb}}; }
	# The read of the monitors that are not deleted
	elsif ($q =~ /^SELECT subtype,class,apptype,items,descr,custom FROM cfg_monitor_snmp WHERE subtype IN/) { @r = map { +{ subtype=>$_, class=>'x', apptype=>'y', items=>'Uso', descr=>"Desc $_", custom=>0 } } @b; }
	elsif ($q =~ /^SELECT monitor,cause,expr,severity,wsize,mname FROM alert_type WHERE (mname|monitor) IN \([?,]+\)$/) { my ($c)=($1); my $i=_in($q,\@b);
		@r = map { +{ monitor=>$_->{monitor}, cause=>$_->{cause}, expr=>$_->{expr}, severity=>$_->{severity}, wsize=>$_->{wsize}, mname=>$_->{mname} } } grep { $i->{$_->{$c}} } @{$t->{alert_type}}; }
	elsif ($q =~ /^SELECT monitor FROM alert_type WHERE monitor IN \([?,]+\)$/) { my $i=_in($q,\@b); @r = map { [ $_->{monitor} ] } grep { $i->{$_->{monitor}} } @{$t->{alert_type}}; }
	elsif ($q =~ /^SELECT watch,COUNT\(\*\),COUNT\(DISTINCT id_dev\) FROM metrics WHERE watch IN \([?,]+\) GROUP BY watch$/) { my $i=_in($q,\@b); my (%n,%d);
		foreach (grep { $i->{$_->{watch}} } @{$t->{metrics}}) { $n{$_->{watch}}++; $d{$_->{watch}}{$_->{id_dev}}=1; } @r = map { [ $_, $n{$_}, scalar keys %{$d{$_}} ] } sort keys %n; }
	# list monitors
	elsif ($q =~ /^SELECT monitor,cause,mname FROM alert_type( WHERE (.*))? ORDER BY cause,monitor$/) { my $w = $2 || ''; my @bb=@b;
		my $like = sub { my ($v,$p)=@_; $p =~ s/^%|%$//g; return index(lc $v, lc $p) >= 0; };
		foreach my $a (sort { $a->{cause} cmp $b->{cause} || $a->{monitor} cmp $b->{monitor} } @{$t->{alert_type}}) {
			my @x=@bb; my $ok=1;
			if ($w =~ /monitor LIKE \? OR cause LIKE \? OR mname LIKE \?/) { my @p=splice(@x,0,3); $ok &&= ($like->($a->{monitor},$p[0]) || $like->($a->{cause},$p[1]) || $like->($a->{mname},$p[2])); }
			if ($w =~ /monitor IN \(SELECT watch FROM metrics WHERE id_dev IN \(([?,]+)\)\)/) { my %d=map{$_=>1} @x; $ok &&= scalar(grep { $d{$_->{id_dev}} && $_->{watch} eq $a->{monitor} } @{$t->{metrics}}); }
			push @r, { monitor=>$a->{monitor}, cause=>$a->{cause}, mname=>$a->{mname} } if ($ok);
		} }
	elsif ($q =~ /^SELECT monitor,COUNT\(\*\) FROM cfg_notifications WHERE monitor IN \([?,]+\) GROUP BY monitor$/) { my $i=_in($q,\@b); my %n;
		$n{$_->{monitor}}++ foreach (grep { $i->{$_->{monitor}} } @{$t->{cfg_notifications}}); @r = map { [ $_, $n{$_} ] } sort keys %n; }
	else { die "query not simulated: $q"; }
	return [ map { ($slice && ref($_) eq 'HASH') ? {%$_} : $_ } @r ];
}
sub selectcol_arrayref {
my ($s,$q,$attr,$v)=@_; my $t=$s->{t};
	return [ map { $_->{id_dev} } grep { $_->{ip} eq $v } @{$t->{devices}} ] if ($q =~ /WHERE ip=\?/);
	return [ map { $_->{id_dev} } grep { lc("$_->{name}.$_->{domain}") eq $v } @{$t->{devices}} ] if ($q =~ /LOWER\(CONCAT\(name,'\.',domain\)\)=\?/);
	die "query not simulated: $q";
}
sub selectrow_array {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q eq 'SELECT id_alert_type FROM alert_type WHERE monitor=?') { my ($a)=grep { $_->{monitor} eq $b[0] } @{$t->{alert_type}}; return $a ? ($a->{id_alert_type}) : (); }
	die "query not simulated: $q";
}
sub selectrow_hashref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my ($a) = grep { $_->{monitor} eq $b[0] } @{$t->{alert_type}};
	return $a ? { cause=>$a->{cause} } : undef if ($q eq 'SELECT cause FROM alert_type WHERE monitor=? FOR UPDATE');
	return $a ? { expr=>$a->{expr}, severity=>$a->{severity}, wsize=>$a->{wsize} } : undef if ($q eq 'SELECT expr,severity,wsize FROM alert_type WHERE monitor=?');
	die "query not simulated: $q";
}
sub do {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	die "simulated failure\n" if ($t->{fail_do} && ($q =~ /$t->{fail_do}/));
	if ($q =~ /^UPDATE (metrics|prov_template_metrics2iid) SET watch='0' WHERE watch=\?$/) { $_->{watch}='0' foreach (grep { $_->{watch} eq $b[0] } @{$t->{$1}}); }
	elsif ($q eq 'DELETE FROM alerts WHERE watch=?') { $t->{alerts} = [ grep { $_->{watch} ne $b[0] } @{$t->{alerts}} ]; }
	elsif ($q eq "DELETE FROM tips WHERE id_ref=? AND tip_type='id_alert_type'") { $t->{tips} = [ grep { !($_->{id_ref} eq $b[0] && $_->{tip_type} eq 'id_alert_type') } @{$t->{tips}} ]; }
	elsif ($q =~ /^DELETE FROM (\w+) WHERE id_cfg_notification=\?$/) { my $tb=$1; $t->{$tb} = [ grep { $_->{id_cfg_notification} != $b[0] } @{_rows($s,$tb)} ]; }
	elsif ($q eq 'DELETE FROM alert_type WHERE monitor=?') { $t->{alert_type} = [ grep { $_->{monitor} ne $b[0] } @{$t->{alert_type}} ]; }
	else { die "do not simulated: $q"; }
	return 1;
}
sub begin_work { $_[0]{saved}=Storable::dclone($_[0]{t}); }
sub commit     { }
sub rollback   { %{$_[0]{t}} = %{$_[0]{saved}}; }

# What mysql does with db.sql, enough for its INSERT and UPDATE lines
# What MariaDB does with the checks of db.sql, enough for the ones cnm-control writes
sub _count {
my ($t,$tb,$w)=@_;
	my @r = @{$t->{$tb}||[]};
	if ($w =~ /^monitor='([^']*)'(?: OR id_alert_type=(\d+))?$/) { my ($m,$i)=($1,$2); return scalar grep { $_->{monitor} eq $m || (defined $i && $_->{id_alert_type}==$i) } @r; }
	if ($w =~ /^(\w+) IN \(([\d,]+)\)( AND watch='0')?$/) { my ($c,$l,$z)=($1,$2,$3); my %i=map{$_=>1} split(/,/,$l); return scalar grep { $i{$_->{$c}} && ((! $z) || $_->{watch} eq '0') } @r; }
	die "check not simulated: $tb WHERE $w";
}
sub run_sql {
my ($t0,$sql)=@_;
	my $t = Storable::dclone($t0);		# all or nothing: the copy, and only at the end
	my $v = qr/(?:NULL|'(?:[^']|'')*')/;
	foreach my $l (split(/\n/, $sql)) {
		next if ($l =~ /^(--|SET NAMES|START TRANSACTION|COMMIT|DELIMITER|BEGIN NOT ATOMIC|END\/\/)/ || $l eq '');
		if ($l =~ /^  IF \(SELECT COUNT\(\*\) FROM (\w+) WHERE (.*)\) <> (\d+) THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '(.*)'; END IF;$/) {
			my ($tb,$w,$n,$m)=($1,$2,$3,$4);
			die "ERROR 1644 (45000): $m\n" if (_count($t,$tb,$w) != $n);
			next;
		}
		if ($l =~ /^INSERT INTO (\w+) \((.*?)\) VALUES \((.*)\);$/) {
			my ($tb,$c,$vs)=($1,$2,$3);
			my @c = map { s/`//gr } split(/,/,$c);
			my @v = map { $_ eq 'NULL' ? undef : (s/^'|'$//gr =~ s/''/'/gr) } ($vs =~ /($v)(?:,|$)/g);
			die "columns ".scalar(@c)." values ".scalar(@v).": $l" if (@c != @v);
			my %r; @r{@c}=@v;
			die "duplicate $tb $PK{$tb}=$r{$PK{$tb}}" if (grep { "$_->{$PK{$tb}}" eq "$r{$PK{$tb}}" } @{$t->{$tb}||[]});
			push @{$t->{$tb}}, \%r;
		}
		elsif ($l =~ /^UPDATE (\w+) SET watch=($v) WHERE (\w+)=(\d+) AND watch='0';$/) {
			my ($tb,$w,$c,$id)=($1,$2,$3,$4); $w =~ s/^'|'$//g; $w =~ s/''/'/g;
			$_->{watch}=$w foreach (grep { $_->{$c}==$id && $_->{watch} eq '0' } @{$t->{$tb}});
		}
		else { die "sql not simulated: $l"; }
	}
	%$t0 = %$t;
}

#--- Test -------------------------------------------------------------------------
package main;

my $M = 'CNMControl::Kind::Monitor';
my $MON = 's_disk_mibhost-489a770c';
sub base {
	return {
		alert_type => [ { id_alert_type=>31, monitor=>$MON, cause=>'DISCO UMBRAL50', expr=>'v1>50', severity=>2, wsize=>0, mname=>'disk_mibhost', type=>'snmp', subtype=>'disk_mibhost' },
							 { id_alert_type=>32, monitor=>'s_cpu-aaaa', cause=>'CPU alta', expr=>'v1>90', severity=>1, wsize=>300, mname=>'cpu', type=>'snmp', subtype=>'cpu' } ],
		tips => [ { id_tip=>501, id_ref=>$MON, tip_type=>'id_alert_type', name=>'CNM-Info', descr=>"Disco 'lleno'", hiid=>'' },
					 { id_tip=>502, id_ref=>'s_cpu-aaaa', tip_type=>'id_alert_type', name=>'CNM-Info', descr=>'CPU', hiid=>'' },
					 { id_tip=>503, id_ref=>$MON, tip_type=>'id_dev', name=>'otro', descr=>'no es del monitor', hiid=>'' } ],
		metrics => [ { id_metric=>1001, id_dev=>1, name=>'disk_mibhost-1', watch=>$MON }, { id_metric=>1002, id_dev=>1, name=>'disk_mibhost-2', watch=>$MON },
						 { id_metric=>1003, id_dev=>2, name=>'disk_mibhost-1', watch=>$MON }, { id_metric=>1004, id_dev=>2, name=>'cpu', watch=>'s_cpu-aaaa' } ],
		prov_template_metrics => [ { id_template_metric=>71, id_dev=>1 }, { id_template_metric=>72, id_dev=>2 }, { id_template_metric=>73, id_dev=>3 } ],
		prov_template_metrics2iid => [ { id_tm2iid=>801, id_template_metric=>71, hiid=>'h1', watch=>$MON }, { id_tm2iid=>802, id_template_metric=>72, hiid=>'h2', watch=>$MON },
												 { id_tm2iid=>803, id_template_metric=>73, hiid=>'h3', watch=>$MON }, { id_tm2iid=>804, id_template_metric=>72, hiid=>'h4', watch=>'s_cpu-aaaa' } ],
		alerts => [ { id_alert=>9001, id_device=>1, mname=>'disk_mibhost-1', watch=>$MON, cause=>'DISCO UMBRAL50' }, { id_alert=>9002, id_device=>2, mname=>'cpu', watch=>'s_cpu-aaaa', cause=>'CPU alta' } ],
		cfg_notifications => [ { id_cfg_notification=>40, monitor=>$MON, name=>'Disco - NOC', id_alert_type=>31 }, { id_cfg_notification=>41, monitor=>$MON, name=>'Disco - Guardia', id_alert_type=>31 },
									  { id_cfg_notification=>42, monitor=>'s_cpu-aaaa', name=>'CPU - NOC', id_alert_type=>32 } ],
		cfg_notification2device => [ { id_n2d=>1, id_cfg_notification=>40, id_device=>1, hiid=>'h1', mname=>'disk_mibhost-1' }, { id_n2d=>2, id_cfg_notification=>40, id_device=>2, hiid=>'h2', mname=>'disk_mibhost-1' },
												{ id_n2d=>3, id_cfg_notification=>42, id_device=>2, hiid=>'h4', mname=>'cpu' } ],
		cfg_notification2transport => [ { id_n2t=>1, id_cfg_notification=>40, id_register_transport=>1 }, { id_n2t=>2, id_cfg_notification=>41, id_register_transport=>2 }, { id_n2t=>3, id_cfg_notification=>42, id_register_transport=>1 } ],
		cfg_notification2app => [ { id_n2a=>1, id_cfg_notification=>41, id_monitor_app=>21 } ],
		notifications => [ { id_notification=>7001, id_cfg_notification=>40, msg=>'enviado 1' }, { id_notification=>7002, id_cfg_notification=>40, msg=>'enviado 2' },
								 { id_notification=>7003, id_cfg_notification=>42, msg=>'cpu' } ],
	};
}
my @WS;
sub ctx { my ($t,%x)=@_; @WS=(); return { dbh=>FakeMD->new($t), cid=>'default', cache=>{}, pending=>{},
	provision=>sub { return bless {}, 'FakeProv'; }, %x }; }
{ package FakeProv; sub istore { return bless {}, 'FakeStore'; }
  package FakeStore; sub set_graph_subtables {} sub consolidate_work_tables {} sub error { return ''; } sub errorstr { return ''; }
  sub store_crawler_work { my ($s,$dbh,$id)=@_; die "simulated work failure\n" if ($dbh->{t}{fail_ws}); push @WS, $id; return 1; } }
sub del { return { kind=>'monitor', monitor=>$MON, cause=>'DISCO UMBRAL50', state=>'absent', @_ }; }
sub xplan { my ($t,$res,%x)=@_; my ($bk,$err) = validate_state({ version=>1, resources=>$res }); die "invalid: @$err" if (@$err); my $c=ctx($t,%x); return (make_plan($c,$bk),$c,$bk); }
sub errs { my $p=shift; return join("\n", @{$p->{errors}}, @{$p->{derived}||[]}); }
sub ntext { my $p=shift; return join("\n", map { $_->{text} } @{$p->{actions}}); }

#--- validate ----------------------------------------------------------------------
{
	my ($n,$e) = $M->validate(del(cause=>'  DISCO UMBRAL50 '));
	is(($e // '').'|'.join(',', map { "$_=$n->{$_}" } sort keys %$n), "|absent=1,cause=DISCO UMBRAL50,kind=monitor,monitor=$MON", 'absent: monitor y cause');
	(undef,$e) = $M->validate({ kind=>'monitor', monitor=>$MON, state=>'absent' });
	like($e, qr/hacen falta su identificador \("monitor"\) y su "cause"/, 'absent sin cause: error');
	(undef,$e) = $M->validate({ kind=>'monitor', cause=>'X', state=>'absent' });
	like($e, qr/hacen falta su identificador/, 'absent sin monitor: error');
	(undef,$e) = $M->validate(del(subtype=>'disk_mibhost'));
	like($e, qr/solo van "monitor" y "cause" \(sobran: subtype\)/, 'absent con otras claves: error');
	(undef,$e) = $M->validate(del(state=>'borrar'));
	like($e, qr/state: "absent" \(borrarlo\) o "present"/, 'state no valido');
	(undef,$e) = $M->validate(del(monitor=>"x'; drop"));
	like($e, qr/monitor no valido/, 'identificador con caracteres raros: error');
	(undef,$e) = $M->validate(del(cause=>'   '));
	like($e, qr/falta "cause"/, 'cause vacia: error');
	my (undef,$ep) = validate_state({ version=>1, resources=>[ { %{del()}, _from_profile=>1 } ] });
	like(join(' ',@$ep), qr/solo desde un fichero con -f/, 'absent desde un perfil: error (B11)');
}

#--- plan ----------------------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, [ del() ]);
	is(errs($p), '', 'borrar: sin errores');
	is(ntext($p), "$MON 'DISCO UMBRAL50' (disk_mibhost): se quita de 3 metricas de 3 dispositivos (y de 3 filas de plantilla); se borran 1 alerta abierta (sin pasar al historico), "
					 ."su documentacion y 2 avisos (40 'Disco - NOC', 41 'Disco - Guardia') con 2 filas de dispositivo, 2 transportes, 1 aplicacion, 2 avisos enviados (historico)",
		'borrar: el plan dice todo lo que borra');
	is_deeply($p->{actions}[0]{devices}, [1,2,3], '... sus dispositivos: los de sus metricas y los de sus filas de plantilla');
	like(CNMControl::Core::plan_text($p), qr/BORRA: monitor en 1/, '... y BORRA lo cuenta');
	($p) = xplan($t, [ del(cause=>'disco umbral50') ]);
	is(errs($p).'|'.scalar(@{$p->{actions}}), '|1', 'la causa, sin mayusculas: es la suya');
	($p) = xplan($t, [ del(cause=>'Otra causa') ]);
	like(errs($p), qr/el monitor $MON tiene la causa 'DISCO UMBRAL50', no 'Otra causa': no se borra/, 'identificador y causa que no coinciden: error');
	($p) = xplan($t, [ del(monitor=>'s_x-00000000') ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'ya borrado: sin cambios');
	# Deleting one and changing another in the same state
	my $cat = { cpu=>{ type=>'snmp', cfg=>1, descr=>'Uso de CPU' }, disk_mibhost=>{ type=>'snmp', cfg=>1, descr=>'Uso de disco' } };
	($p) = xplan($t, [ del(), { kind=>'monitor', subtype=>'cpu', cause=>'CPU alta', expr=>{ red=>'v1>95' }, window=>300 } ], cache=>{ subtypes=>$cat });
	is(errs($p).'|'.join(',', map { "$_->{op} $_->{id}" } @{$p->{actions}}), "|delete $MON,update s_cpu-aaaa", 'borrar uno y cambiar otro en el mismo estado');
	# Avisos whose monitor and id_alert_type disagree (decision A): an error, nothing deleted
	my $ta = base(); push @{$ta->{cfg_notifications}}, { id_cfg_notification=>44, monitor=>$MON, name=>'Viejo', id_alert_type=>0 };
	($p) = xplan($ta, [ del() ]);
	like(errs($p), qr/el monitor $MON \(id_alert_type 31\): el aviso 44 'Viejo' tiene monitor '$MON' e id_alert_type 0, que no coinciden .*: no se borra nada; corregir antes el aviso/, 'aviso con su monitor y otro id_alert_type: error');
	is(scalar(@{$p->{actions}}), 0, '... y no borra nada');
	$ta = base(); push @{$ta->{cfg_notifications}}, { id_cfg_notification=>45, monitor=>'s_otro-1', name=>'Ajeno', id_alert_type=>31 };
	($p) = xplan($ta, [ del() ]);
	like(errs($p), qr/el aviso 45 'Ajeno' tiene monitor 's_otro-1' e id_alert_type 31, que no coinciden/, 'aviso con su id_alert_type y otro monitor (el motor lo envia por el): error');
	$ta = base(); push @{$ta->{cfg_notifications}}, { id_cfg_notification=>46, monitor=>'s_cpu-aaaa', name=>'De la CPU', id_alert_type=>32 };
	($p) = xplan($ta, [ del() ]);
	is(errs($p).'|'.scalar(@{$p->{actions}[0]{avisos}}), '|2', 'un aviso coherente de otro monitor: ni error ni se borra');
	my $t1 = base(); $t1->{cfg_notifications} = [ grep { $_->{monitor} ne $MON } @{$t1->{cfg_notifications}} ]; $t1->{alerts}=[];
	($p) = xplan($t1, [ del() ]);
	like(ntext($p), qr/se borran 0 alertas abiertas \(sin pasar al historico\), su documentacion y 0 avisos$/, 'sin avisos ni alertas: lo dice');

	# Limits (B11): the product's
	local $CNMControl::Limits::PRODUCT_FILE = "$FindBin::Bin/../rules/limits.json";
	local $CNMControl::Limits::LOCAL_FILE = "/nonexistent/limits.json";
	my ($l,undef,$le) = CNMControl::Limits::load_limits();
	is(($le // '')."|$l->{max_delete}{monitor}", '|10', 'tope del producto: 10 monitores');
	($p) = xplan($t, [ del() ]);
	is_deeply(CNMControl::Core::check_deletes($p,$l,undef), [], '1 de 10: bien');
	like(join(' ',@{CNMControl::Core::check_deletes($p,{ max_delete=>{ monitor=>0 } },undef)}), qr/borra 1 monitor y el tope \(max_delete\.monitor/, 'tope 0: error');
}

#--- The same state uses the monitor it deletes: two steps --------------------------
{
	my $ctx = { mon_deleted=>{ $MON=>"'DISCO UMBRAL50'" } };
	# A metric that puts it as its watch (by identifier; by cause it resolves to the same id)
	my ($id,$sh,$e) = CNMControl::Kind::Metric::_watch_id({ watch=>$MON, subtype=>'disk_mibhost' }, { monitors=>{ $MON=>'disk_mibhost' } }, $ctx);
	like($e, qr/el monitor $MON se borra en este mismo estado: no se puede poner en una metrica/, 'metrica con el monitor borrado: error');
	($id,$sh,$e) = CNMControl::Kind::Metric::_watch_id({ watch=>'DISCO UMBRAL50', subtype=>'disk_mibhost' }, { monitors=>{}, bycause=>{ 'disco umbral50'=>[ [ $MON, 'DISCO UMBRAL50' ] ] } }, $ctx);
	like($e, qr/se borra en este mismo estado/, '... tambien por su causa');
	($id,$sh,$e) = CNMControl::Kind::Metric::_watch_id({ watch=>'s_cpu-aaaa', subtype=>'cpu' }, { monitors=>{ 's_cpu-aaaa'=>'cpu' } }, $ctx);
	is(($e // '')."|$id", '|s_cpu-aaaa', '... otro monitor: bien');
	# An alert response on it
	my $AR = 'CNMControl::Kind::AlertResponse';
	my ($acc,$err,$w) = $AR->diff({ kind=>'alert-response', name=>'Nuevo', monitor=>$MON, _mon=>{ id=>$MON, show=>"'DISCO UMBRAL50'", sevs=>[2] } }, { pair=>[] }, $ctx);
	like(join(' ',@$err), qr/el monitor $MON se borra en este mismo estado \(y con el, sus avisos\): borrarlo y cambiar sus avisos son dos pasos/, 'aviso sobre el monitor borrado: error');
	($acc,$err,$w) = $AR->diff({ kind=>'alert-response', id=>40, name=>'Disco - NOC', monitor=>'s_cpu-aaaa', _mon=>{ id=>'s_cpu-aaaa', show=>"'CPU alta'", sevs=>[1] } },
										{ row=>{ id_cfg_notification=>40, monitor=>$MON, name=>'Disco - NOC' }, pair=>[] }, $ctx);
	like(join(' ',@$err), qr/el aviso 40 es del monitor $MON, que se borra en este mismo estado/, 'pasar a otro monitor un aviso del monitor borrado: error');
	($acc,$err,$w) = $AR->diff({ kind=>'alert-response', id=>40, name=>'Disco - NOC', absent=>1 }, { row=>{ id_cfg_notification=>40, monitor=>$MON, name=>'Disco - NOC' } }, $ctx);
	is(scalar(@$acc).'|'.join(' ',@$err).'|'.join(' ',@$w), "0||el aviso 40 'Disco - NOC' lo borra ya el monitor $MON, que se borra en este mismo estado",
		'borrar un aviso que ya borra el monitor: nada, con un aviso');
	($acc,$err,$w) = $AR->diff({ kind=>'alert-response', id=>40, name=>'Otro', absent=>1 }, { row=>{ id_cfg_notification=>40, monitor=>$MON, name=>'Disco - NOC' } }, $ctx);
	like(join(' ',@$err), qr/se llama 'Disco - NOC', no 'Otro'/, '... con otro nombre, el error de siempre (B5)');
	# Another monitor resource on the same monitor
	my $cur = { cat=>{ type=>'snmp', cfg=>1 }, info=>{}, rows=>{ $MON=>{ monitor=>$MON, mname=>'disk_mibhost', cause=>'DISCO UMBRAL50', expr=>'v1>50', severity=>2 } }, by=>{}, taken=>{}, use=>{}, declared=>{} };
	($acc,$err,$w) = $M->diff({ kind=>'monitor', subtype=>'disk_mibhost', monitor=>$MON, cause=>'DISCO UMBRAL60', expr=>{ 2=>'v1>60' } }, $cur, $ctx);
	like(join(' ',@$err), qr/el monitor $MON se borra en este mismo estado: borrarlo y cambiarlo son dos pasos/, 'borrar y cambiar el mismo monitor: error');
	($acc,$err,$w) = $M->diff({ kind=>'monitor', subtype=>'disk_mibhost', monitor=>$MON, cause=>'DISCO UMBRAL60', expr=>{ 2=>'v1>60' } }, $cur, {});
	is(join(' ',@$err).'|'.scalar(@$acc), '|1', '... sin borrarlo, se cambia');
}

#--- The copy (B8) ---------------------------------------------------------------------
my $dir = tempdir(CLEANUP=>1);
my $LIM = { max_delete=>{ monitor=>10 }, backup=>{ max_mb=>2048, min_free_pct=>20 } };
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, [ del() ]);
	my $um = umask(000);
	my ($sum,$be) = CNMControl::Core::backup_deletes($c,$p,"$dir/backup",$LIM, sub { return (50e9, 84e9); });
	umask($um);
	is($be // '', '', 'copia: sin errores');
	# alert_type 1, tips 1, alerts 1, avisos 2 + n2t 2 + n2a 1 + n2d 2 + enviados 2
	is("$sum->{objects}|$sum->{rows}", '1|11', 'copia: 1 objeto, 11 filas en db.sql (sin sus alertas)');
	is(join(',', map { sprintf('%04o', (stat("$dir/backup/$_"))[2] & 07777) } qw(manifest.json state.json db.sql LEEME.txt alertas.sql)), '0600,0600,0600,0600,0600', 'copia: 0600, tambien alertas.sql');
	my $als = do { local $/; open(my $fh,'<:raw',"$dir/backup/alertas.sql"); <$fh> };
	like($als, qr/^-- cnm-control: copia solo como registro\. NO se aplica.*\n-- monitor $MON 'DISCO UMBRAL50'\nINSERT INTO alerts .*'9001'/s, 'alertas.sql: sus alertas abiertas, solo como registro');
	unlike($als, qr/9002/, '... no las de otro monitor');
	my $sql = do { local $/; open(my $fh,'<:raw',"$dir/backup/db.sql"); <$fh> };
	if ($ENV{CTL_KEEP_SQL}) { open(my $kf,'>:raw',$ENV{CTL_KEEP_SQL}); print $kf $sql; close($kf); }		# to try it in a real MariaDB
	like($sql, qr/INSERT INTO alert_type \(`cause`,`expr`,`id_alert_type`.*\) VALUES \('DISCO UMBRAL50','v1>50','31',/, 'db.sql: el monitor con su id');
	like($sql, qr/INSERT INTO tips .*'Disco ''lleno'''/, 'db.sql: su documentacion, con las comillas escapadas');
	unlike($sql, qr/INSERT INTO alerts/, 'db.sql: sin sus alertas (decision B)');
	like($sql, qr/^START TRANSACTION;\n-- Comprobaciones: .*\nDELIMITER \/\/\nBEGIN NOT ATOMIC\n(  IF .*\n){4}END\/\/\nDELIMITER ;\n-- monitor /m, 'db.sql: las comprobaciones, dentro de la transaccion y antes de escribir nada (decision C)');
	like($sql, qr/IF \(SELECT COUNT\(\*\) FROM alert_type WHERE monitor='$MON' OR id_alert_type=31\) <> 0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'cnm-control: el monitor $MON ya existe \(o su id_alert_type\): no se restaura nada'; END IF;/, '... el monitor, que no exista');
	like($sql, qr/FROM cfg_notifications WHERE id_cfg_notification IN \(40,41\)\) <> 0 /, '... sus avisos, que no existan');
	like($sql, qr/FROM metrics WHERE id_metric IN \(1001,1002,1003\) AND watch='0'\) <> 3 /, '... sus metricas, que esten y sin monitor');
	like($sql, qr/FROM prov_template_metrics2iid WHERE id_tm2iid IN \(801,802,803\) AND watch='0'\) <> 3 /, '... y sus filas de plantilla');
	unlike($sql, qr/no es del monitor/, 'db.sql: las otras filas de tips con su id_ref, no');
	is(scalar(() = $sql =~ /^UPDATE metrics SET watch='$MON' WHERE id_metric=\d+ AND watch='0';$/mg).'|'.scalar(() = $sql =~ /^UPDATE prov_template_metrics2iid SET watch='$MON' WHERE id_tm2iid=\d+ AND watch='0';$/mg),
		'3|3', 'db.sql: lo que le devuelve sus metricas y filas de plantilla (solo si siguen sin monitor)');
	unlike($sql, qr/'s_cpu-aaaa'|'CPU - NOC'/, 'db.sql: nada de otro monitor ni de sus avisos');
	my $lee = do { local $/; open(my $fh,'<:raw',"$dir/backup/LEEME.txt"); <$fh> };
	like($lee, qr/alertas\.sql son sus alertas abiertas, solo como registro: NO se aplica/, 'LEEME: alertas.sql no se aplica');
	like($lee, qr/Monitor $MON: despues de mysql onm < db\.sql, que sus dispositivos lean la configuracion: \/opt\/crawler\/bin\/workset -c default -i 1,2,3\n/, 'LEEME: el workset de sus dispositivos despues de restaurar');
	my $man = JSON->new->decode(do { local $/; open(my $fh,'<:raw',"$dir/backup/manifest.json"); <$fh> });
	is(join(',', @{$man->{deleted}[0]{devices}}).'|'.$man->{deleted}[0]{counts}{avisos}, '1,2,3|2', 'manifest: sus dispositivos y lo que arrastra');
	my $st = JSON->new->decode(do { local $/; open(my $fh,'<:raw',"$dir/backup/state.json"); <$fh> });
	is(JSON->new->canonical->encode($st->{resources}[0]), '{"cause":"DISCO UMBRAL50","expr":{"orange":"v1>50"},"kind":"monitor","subtype":"disk_mibhost"}', 'state.json: para crearlo de nuevo');
	my ($ns,$ne) = validate_state({ version=>1, resources=>$st->{resources} });
	is(join(' ',@$ne), '', '... y es un estado valido');

	# Apply
	my $e = apply_plan($c,$p);
	is_deeply($e, [], 'borrar: aplica');
	is(scalar(grep { $_->{monitor} eq $MON } @{$t->{alert_type}}), 0, '... el monitor, borrado');
	is(join(',', map { scalar(grep { ($_->{watch}//'') eq $MON } @{$t->{$_}}) } qw(metrics prov_template_metrics2iid alerts)), '0,0,0', '... ni metricas, ni filas de plantilla, ni alertas con el');
	is(join(',', map { $_->{watch} } sort { $a->{id_metric} <=> $b->{id_metric} } @{$t->{metrics}}), '0,0,0,s_cpu-aaaa', '... sus metricas, sin monitor (watch=0); las otras, igual');
	is(join(',', map { $_->{id_tip} } @{$t->{tips}}), '502,503', '... su documentacion, borrada; las otras, no');
	is(join(',', map { scalar(@{$t->{$_}}) } qw(cfg_notifications cfg_notification2device cfg_notification2transport cfg_notification2app notifications)), '1,1,1,0,1',
		'... sus avisos con todas sus tablas (sin huerfanos); el del otro monitor, intacto');
	is(join(',', @WS), '1,2,3', '... y workset de sus dispositivos');
	my $p2 = make_plan(ctx($t), validate_state({ version=>1, resources=>[ del() ] }));
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', '... y el plan repetido, sin cambios');

	# Restore (B9): db.sql gives back the tables as they were
	my $t_del = Storable::dclone($t);
	FakeMD::run_sql($t, $sql);
	$orig->{alerts} = [ grep { $_->{watch} ne $MON } @{$orig->{alerts}} ];		# not put back (B)
	my $norm = sub { my $x = Storable::dclone(shift); foreach my $tb (keys %$x) { next if (ref($x->{$tb}) ne 'ARRAY'); $x->{$tb} = [ sort { $a->{$PK{$tb}} <=> $b->{$PK{$tb}} } map { my $r=$_; +{ map { ($_ => (defined $r->{$_} ? "$r->{$_}" : undef)) } keys %$r } } @{$x->{$tb}} ]; } return $x; };
	is_deeply($norm->($t), $norm->($orig), 'restaurar: db.sql deja todo como estaba, con los mismos ids (menos sus alertas)');
	# Restoring twice: the check stops it, and nothing changes
	my $t2 = Storable::dclone($t);
	eval { FakeMD::run_sql($t, $sql); };
	like($@, qr/^ERROR 1644 \(45000\): cnm-control: el monitor $MON ya existe \(o su id_alert_type\): no se restaura nada/, 'restaurar dos veces: para en la comprobacion');
	is_deeply($t, $t2, '... y no cambia nada');
	# A metric with another monitor since the delete: it stops, and nothing is written
	my $t3 = Storable::dclone($t_del); $_->{watch}='s_cpu-aaaa' foreach (grep { $_->{id_metric}==1002 } @{$t3->{metrics}});
	my $t3b = Storable::dclone($t3);
	eval { FakeMD::run_sql($t3, $sql); };
	like($@, qr/alguna metrica de $MON ya no esta o tiene otro monitor: no se restaura nada/, 'una metrica con otro monitor: para');
	is_deeply($t3, $t3b, '... y no escribe nada (ni el monitor)');
	my $t4 = Storable::dclone($t_del); $t4->{metrics} = [ grep { $_->{id_metric}!=1003 } @{$t4->{metrics}} ];
	eval { FakeMD::run_sql($t4, $sql); };
	like($@, qr/alguna metrica de $MON ya no esta/, 'una metrica borrada: para');
	my $t5 = Storable::dclone($t_del); $_->{watch}='x' foreach (grep { $_->{id_tm2iid}==803 } @{$t5->{prov_template_metrics2iid}});
	eval { FakeMD::run_sql($t5, $sql); };
	like($@, qr/alguna fila de plantilla de $MON ya no esta o tiene otro monitor/, 'una fila de plantilla con otro monitor: para');
	my $t6 = Storable::dclone($t_del); push @{$t6->{cfg_notifications}}, { id_cfg_notification=>41, monitor=>'otro', name=>'x', id_alert_type=>0 };
	eval { FakeMD::run_sql($t6, $sql); };
	like($@, qr/algun aviso de $MON ya existe/, 'un aviso con su id: para');
}

#--- Preconditions and failures ------------------------------------------------------
{
	my $t = base();
	my ($p,$c) = xplan($t, [ del() ]);
	$_->{cause}='OTRA' foreach (grep { $_->{monitor} eq $MON } @{$t->{alert_type}});
	my $e = apply_plan($c,$p);
	like(join(' ',@$e), qr/ahora tiene la causa 'OTRA' \(cambiada despues del plan\): no se borra/, 'precondicion: causa cambiada entre plan y apply');
	is(scalar(grep { $_->{watch} eq $MON } @{$t->{metrics}}), 3, '... y no toca nada');
	is(scalar(@WS), 0, '... ni workset');

	$t = base(); ($p,$c) = xplan($t, [ del() ]);
	push @{$t->{cfg_notifications}}, { id_cfg_notification=>43, monitor=>$MON, name=>'Nuevo', id_alert_type=>31 };
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/sus avisos han cambiado despues del plan \(40,41,43\): volver a calcular el plan/, 'precondicion: un aviso nuevo entre plan y apply');
	$t = base(); ($p,$c) = xplan($t, [ del() ]);
	push @{$t->{cfg_notifications}}, { id_cfg_notification=>47, monitor=>'s_otro-1', name=>'Ajeno', id_alert_type=>31 };
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/sus avisos han cambiado despues del plan \(40,41,47\)/, 'precondicion: tambien uno que solo tiene su id_alert_type');
	is(scalar(@{$t->{alert_type}}), 2, '... y no borra nada');

	$t = base(); ($p,$c) = xplan($t, [ del() ]);
	$t->{alert_type} = [ grep { $_->{monitor} ne $MON } @{$t->{alert_type}} ];
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/ya no existe \(borrado despues del plan\)/, 'precondicion: borrado entre plan y apply');

	$t = base(); ($p,$c) = xplan($t, [ del() ]); $t->{fail_do} = '^DELETE FROM alert_type';
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/monitores \(deshecho\): simulated failure/, 'un fallo a mitad: se deshace');
	delete $t->{fail_do};
	is_deeply([ map { scalar(@{$t->{$_}}) } qw(alert_type tips alerts cfg_notifications notifications) ], [2,3,2,3,3], '... todo como estaba');
	is(scalar(grep { $_->{watch} eq $MON } @{$t->{metrics}}).'|'.scalar(@WS), '3|0', '... sus metricas con el monitor, y sin workset');

	$t = base(); ($p,$c) = xplan($t, [ del() ]); $t->{fail_ws} = 1;
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/monitores borrados, pero sus dispositivos no han leido la configuracion \(simulated work failure\)\. Ejecutar: \/opt\/crawler\/bin\/workset -c default -i 1,2,3/, 'workset que falla: borrado, y dice como terminarlo');
	is(scalar(grep { $_->{monitor} eq $MON } @{$t->{alert_type}}), 0, '... el monitor, borrado');
}

#--- list monitors: to find the identifier ---------------------------------------------
{
	my $t = base(); $t->{devices} = [ { id_dev=>1, name=>'srv-01', domain=>'local', ip=>'10.0.0.1' }, { id_dev=>2, name=>'srv-02', domain=>'local', ip=>'10.0.0.2' } ];
	my $c = ctx($t);
	my $f = sub { my ($l,$e) = $M->listing($c, { @_ }); return $e if ($e); return join(' ; ', map { my $x=$_; join('|', map { $x->{$_} } qw(monitor causa subtipo metricas dispositivos avisos alertas)) } @$l); };
	is($f->(), "s_cpu-aaaa|CPU alta|cpu|1|1|1|1 ; $MON|DISCO UMBRAL50|disk_mibhost|3|2|2|1", 'list monitors: por causa, con lo que usa cada uno');
	is($f->(search=>'umbral'), "$MON|DISCO UMBRAL50|disk_mibhost|3|2|2|1", '--search: la causa, sin mayusculas');
	is($f->(search=>'cpu-aa'), 's_cpu-aaaa|CPU alta|cpu|1|1|1|1', '--search: el identificador');
	is($f->(device=>'srv-01.local'), "$MON|DISCO UMBRAL50|disk_mibhost|3|2|2|1", '--device: los monitores de sus metricas');
	is($f->(device=>'10.0.0.2'), "s_cpu-aaaa|CPU alta|cpu|1|1|1|1 ; $MON|DISCO UMBRAL50|disk_mibhost|3|2|2|1", '--device por IP');
	like($f->(device=>'nadie.local'), qr/no hay ningun dispositivo 'nadie\.local'/, '--device que no existe: error');
	is($f->(search=>'nada'), '', '--search sin resultados: vacio');
}

#--- The checks of db.sql: the message, escaped and within 128 characters ---------------
{
	my @l = CNMControl::Core::_guards([ { sql=>'SELECT COUNT(*) FROM t WHERE x=1', want=>2, msg=>"el de O'Neill" }, { sql=>'SELECT 1', want=>0, msg=>('x' x 200) } ]);
	like($l[3], qr/^  IF \(SELECT COUNT\(\*\) FROM t WHERE x=1\) <> 2 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'cnm-control: el de O''Neill: no se restaura nada'; END IF;$/, 'comprobacion: la comilla, doblada');
	my ($m) = $l[4] =~ /MESSAGE_TEXT = '(.*)'; END IF;$/;
	is(length($m), 128, '... y el mensaje, 128 caracteres como mucho (lo que admite SIGNAL)');
	is_deeply([ CNMControl::Core::_guards([]) ], [], 'sin comprobaciones, nada');
}

#--- The false warning is gone (custom=0, 9-dic-2026) ---------------------------------
{
	open(my $fh,'<',"$FindBin::Bin/../lib/CNMControl/Kind/Monitor.pm"); my $src = do { local $/; <$fh> };
	unlike($src, qr/al actualizar su plugin, el monitor vuelve/, 'sin el aviso falso de los subtipos del producto');
}

done_testing();
