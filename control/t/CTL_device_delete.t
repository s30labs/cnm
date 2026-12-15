#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of deleting a device (20261209-cnmcontrol-0005; PROY-CNM-cnm-control-Diseno §3.17,
# H1 to H10 of 14-dic-2026):
#   { "kind": "device", "ip": "...", "name": "...", "domain": "...", "state": "absent" }
# As 'delete_device' of the console: its metrics (CNMControl::MetricDelete), its row and the
# rows the console deletes, and the ones it leaves (H2); a device with rows in the tables that
# are empty in production is an error (H3); the history stays (H4); db.sql with its row first
# and whole (H9: with its credentials); a state that deletes a device has only that (H10).
#
#   cd /opt/cnm/control && perl t/CTL_device_delete.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Storable qw(dclone);
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(validate_state make_plan apply_plan check_deletes backup_deletes delete_counts plan_text);
use CNMControl::Kind::Device;
use CNMControl::MetricDelete;

#--- A database with a small SQL: SELECT / DELETE / UPDATE with WHERE of =, <>, IN, NOT IN,
#--- AND, OR and parentheses; and the few joins the code writes ---------------------------
package FakeDD;
sub new { my $c=shift; return bless { t=>shift, log=>[], fail=>shift || {} }, $c; }
sub quote { my ($s,$v)=@_; $v =~ s/'/''/g; return "'$v'"; }
sub _r { my ($s,$tb)=@_; return $s->{t}{$tb} ||= []; }
sub begin_work { my $s=shift; $s->{snap} = Storable::dclone($s->{t}); return 1; }
sub commit { my $s=shift; delete $s->{snap}; $s->{commits}++; return 1; }
sub rollback { my $s=shift; $s->{t} = $s->{snap} if ($s->{snap}); delete $s->{snap}; $s->{rollbacks}++; return 1; }
# Tokens of a condition
sub _tok {
my $w=shift; my @t;
	while ($w =~ /\G\s*(\(|\)|,|<>|=|\?|'(?:[^']|'')*'|-?\d+(?:\.\d+)?|[\w.]+)/gc) { push @t, $1; }
	$w =~ /\G\s*$/gc or die "condition not simulated: $w";
	return \@t;
}
sub _val { my ($t,$b)=@_; return shift(@$b) if ($t eq '?'); if ($t =~ /^'(.*)'$/s) { (my $v=$1) =~ s/''/'/g; return $v; } return $t; }
sub _col { my $c=shift; $c =~ s/^\w+\.(?=\w)//; return $c; }
# expr := and (OR and)* ; and := f (AND f)* ; f := ( expr ) | col op v | col [NOT] IN ( list )
sub _expr {
my ($t,$b,$row)=@_;
	my $v = _and($t,$b,$row);
	while (@$t && uc($t->[0]) eq 'OR') { shift @$t; my $w = _and($t,$b,$row); $v = $v || $w; }
	return $v;
}
sub _and {
my ($t,$b,$row)=@_;
	my $v = _f($t,$b,$row);
	while (@$t && uc($t->[0]) eq 'AND') { shift @$t; my $w = _f($t,$b,$row); $v = $v && $w; }
	return $v;
}
sub _f {
my ($t,$b,$row)=@_;
	if ($t->[0] eq '(') { shift @$t; my $v = _expr($t,$b,$row); (shift(@$t) eq ')') or die "parenthesis"; return $v; }
	my $c = _col(shift @$t); my $have = defined $row->{$c} ? "$row->{$c}" : '';
	my $not = 0;
	if (uc($t->[0]) eq 'NOT') { shift @$t; $not=1; }
	if (uc($t->[0]) eq 'IN') {
		shift @$t; (shift(@$t) eq '(') or die "IN"; my %l;
		while ($t->[0] ne ')') { my $x = shift @$t; next if ($x eq ','); $l{_val($x,$b)}=1; }
		shift @$t;
		my $in = $l{$have} ? 1 : 0;
		return $not ? ! $in : $in;
	}
	my $op = shift @$t; my $v = _val(shift(@$t),$b);
	return ($have eq "$v") if ($op eq '=');
	return ($have ne "$v") if ($op eq '<>');
	die "operator not simulated: $op";
}
sub _where { my ($s,$w,$b,$row)=@_; return 1 if (! defined $w); my @b=@$b; my $t=_tok($w); my $v=_expr($t,\@b,$row); die "condition left: @$t" if (@$t); return $v ? 1 : 0; }
sub _rows {
my ($s,$tb,$w,$b)=@_;
	return grep { $s->_where($w,$b,$_) } @{$s->_r($tb)};
}
sub _sel {
my ($s,$q,@b)=@_; push @{$s->{log}}, $q;
	die "fail: $q\n" if (grep { $q =~ /$_/ } keys %{$s->{fail}});
	my $T=$s->{t};
	# Device::read
	if ($q =~ /^SELECT id_dev,name,domain,ip FROM devices WHERE LOWER\(CONCAT\(name,'\.',domain\)\) IN \([?,]+\)$/) {
		my %i = map { $_=>1 } @b; return map { my $d=$_; +{ map { ($_ => $d->{$_}) } qw(id_dev name domain ip) } } grep { $i{lc "$_->{name}.$_->{domain}"} } @{$s->_r('devices')};
	}
	# MetricDelete::collect
	if ($q =~ /^SELECT m\.id_metric,m\.id_dev,m\.name,m\.type,m\.subtype,m\.file,m\.label,m\.watch,m\.iid,CONCAT\(d\.name,'\.',d\.domain\) AS device FROM metrics m LEFT JOIN devices d ON d\.id_dev=m\.id_dev WHERE m\.id_metric IN \([?,]+\) ORDER BY m\.id_dev,m\.name$/) {
		my %i=map{$_=>1} @b; my @r;
		foreach my $m (sort { $a->{id_dev} <=> $b->{id_dev} || $a->{name} cmp $b->{name} } grep { $i{$_->{id_metric}} } @{$s->_r('metrics')}) {
			my ($d) = grep { $_->{id_dev} == $m->{id_dev} } @{$s->_r('devices')};
			push @r, { (map { ($_ => $m->{$_}) } qw(id_metric id_dev name type subtype file label watch iid)), device=>($d ? "$d->{name}.$d->{domain}" : undef) };
		}
		return @r;
	}
	if ($q =~ /^SELECT n\.id_cfg_notification,COUNT\(\*\) FROM cfg_notification2device n WHERE (.*) GROUP BY n\.id_cfg_notification ORDER BY n\.id_cfg_notification$/) {
		my %n; $n{$_->{id_cfg_notification}}++ foreach ($s->_rows('cfg_notification2device',$1,\@b)); return map { [ $_, $n{$_} ] } sort { $a <=> $b } keys %n;
	}
	if ($q =~ /^SELECT s\.\*, d\.community AS cnmctl_dcom, d\.version AS cnmctl_dver FROM metric2snmp s JOIN metrics m ON m\.id_metric=s\.id_metric LEFT JOIN devices d ON d\.id_dev=m\.id_dev WHERE s\.id_metric IN \([?,]+\) ORDER BY s\.id_metric$/) {
		my %i=map{$_=>1} @b; my @r;
		foreach my $x (sort { $a->{id_metric} <=> $b->{id_metric} } grep { $i{$_->{id_metric}} } @{$s->_r('metric2snmp')}) {
			my ($m) = grep { $_->{id_metric} == $x->{id_metric} } @{$s->_r('metrics')} or next; my ($d) = grep { $_->{id_dev} == $m->{id_dev} } @{$s->_r('devices')};
			push @r, { %$x, cnmctl_dcom=>($d ? $d->{community} : undef), cnmctl_dver=>($d ? $d->{version} : undef) };
		}
		return @r;
	}
	if ($q =~ /^SELECT count\(DISTINCT a\.id_metric\) FROM cfg_views2metrics a,devices b WHERE a\.id_device=b\.id_dev AND a\.id_cfg_view=\?$/) {
		my %d = map { $_->{id_dev}=>1 } @{$s->_r('devices')}; my %m = map { $_->{id_metric}=>1 } grep { $_->{id_cfg_view} == $b[0] && $d{$_->{id_device}} } @{$s->_r('cfg_views2metrics')};
		return ([ scalar keys %m ]);
	}
	# The general forms
	if ($q =~ /^SELECT (.+?) FROM ([\w.]+)(?: WHERE (.+?))?(?: ORDER BY [\w,.]+)?(?: FOR UPDATE)?$/) {
		my ($cols,$tb,$w)=($1,$2,$3);
		my @r = $s->_rows($tb,$w,\@b);
		if ($q =~ /ORDER BY ([\w.]+)/) { my $o=_col($1); $o = (split(/,/,$cols))[0] if ($o eq '1'); $o =~ s/^DISTINCT //; @r = sort { (($a->{$o}//'') =~ /^\d+$/ && ($b->{$o}//'') =~ /^\d+$/) ? $a->{$o} <=> $b->{$o} : ($a->{$o}//'') cmp ($b->{$o}//'') } @r; }
		return ([ scalar @r ]) if ($cols eq 'COUNT(*)');
		return map { +{ %$_ } } @r if ($cols eq '*');
		if ($cols =~ /^DISTINCT (\w+)$/) { my $c=$1; my %u; return map { [ $_ ] } grep { ! $u{$_}++ } map { $_->{$c} } @r; }
		my @c = split(/,/,$cols);
		return map { my $x=$_; +{ map { ($_ => $x->{$_}) } @c } } @r;
	}
	die "query not simulated: $q";
}
sub _list { my ($s,$q,$attr,@r)=@_; return [ map { (ref($_) eq 'HASH' && ! ($attr && $attr->{Slice})) ? [ map { $_[0]{$_} } () ] : $_ } @r ]; }
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_;
	my @r = $s->_sel($q,@b);
	return [ @r ] if ($attr && $attr->{Slice});
	my @c = ($q =~ /^SELECT (.+?) FROM/) ? split(/,/,$1) : ();
	return [ map { ref($_) eq 'HASH' ? [ @{$_}{map { _col($_) } @c} ] : $_ } @r ];
}
sub selectrow_array { my ($s,$q,$attr,@b)=@_; my $r = $s->selectall_arrayref($q,undef,@b); return @{$r->[0] || []}; }
sub selectrow_hashref { my ($s,$q,$attr,@b)=@_; my @r = $s->_sel($q,@b); return $r[0]; }
sub do {
my ($s,$q,$attr,@b)=@_; push @{$s->{log}}, $q;
	die "fail: $q\n" if (grep { $q =~ /$_/ } keys %{$s->{fail}});
	if ($q =~ /^DELETE FROM ([\w.]+) WHERE (.+)$/) {
		my ($tb,$w)=($1,$2); my @keep = grep { ! $s->_where($w,\@b,$_) } @{$s->_r($tb)}; my $n = @{$s->_r($tb)} - @keep; $s->{t}{$tb} = \@keep; return $n || '0E0';
	}
	if ($q =~ /^UPDATE ([\w.]+) SET (.+?) WHERE (.+)$/) {
		my ($tb,$set,$w)=($1,$2,$3); my @sets = map { [ split(/=/,$_,2) ] } split(/,\s*/,$set);
		my $nset = grep { $_->[1] eq '?' } @sets; my @sb = splice(@b,0,$nset); my $n=0;
		foreach my $row (grep { $s->_where($w,\@b,$_) } @{$s->_r($tb)}) { my @v=@sb; foreach my $x (@sets) { $row->{$x->[0]} = ($x->[1] eq '?') ? shift(@v) : $x->[1]; } $n++; }
		return $n || '0E0';
	}
	die "statement not simulated: $q";
}

package main;

#--- The data: the device 7 (to delete), with an SNMP, a latency and an xagent metric; the 8 stays
my $rrd = tempdir(CLEANUP=>1).'/';
sub data {
	open(my $f,'>',"${rrd}f101.rrd"); print $f 'R' x 2000; close $f; chmod 0666, "${rrd}f101.rrd";
	open($f,'>',"${rrd}f102.rrd"); print $f 'L' x 500; close $f;
	return {
		devices => [ { id_dev=>7, name=>'sede-01', domain=>'local', ip=>'10.1.1.10', type=>'Router', critic=>50, geodata=>'', status=>0, version=>2, community=>'clave-v2', wbem_user=>'u', wbem_pwd=>'clave-wbem' },
						 { id_dev=>8, name=>'otro', domain=>'local', ip=>'10.1.1.20', type=>'Router', critic=>50, geodata=>'', status=>0, version=>0, community=>'', wbem_user=>'', wbem_pwd=>'' } ],
		metrics => [ { id_metric=>101, id_dev=>7, name=>'disk_mibhost-1', type=>'snmp', subtype=>'disk_mibhost', file=>'f101.rrd', label=>'Disco', watch=>'0', iid=>'1', status=>0, refresh=>0 },
						 { id_metric=>102, id_dev=>7, name=>'icmp', type=>'latency', subtype=>'mon_icmp', file=>'f102.rrd', label=>'ICMP', watch=>'0', iid=>'ALL', status=>0, refresh=>0 },
						 { id_metric=>103, id_dev=>7, name=>'xa_check', type=>'xagent', subtype=>'xa_check', file=>'', label=>'X', watch=>'0', iid=>'ALL', status=>1, refresh=>0 },
						 { id_metric=>201, id_dev=>8, name=>'icmp', type=>'latency', subtype=>'mon_icmp', file=>'f201.rrd', label=>'ICMP', watch=>'0', iid=>'ALL', status=>0, refresh=>0 } ],
		metric2snmp => [ { id_metric=>101, version=>2, community=>'clave-v2', oid=>'1.3.6' } ],
		metric2latency => [ { id_metric=>102, monitor=>'mon_icmp' }, { id_metric=>201, monitor=>'mon_icmp' } ],
		metric2agent => [ { id_metric=>103, script=>'x.pl' } ],
		cfg_views => [ { id_cfg_view=>5, name=>'V5', nmetrics=>1 }, { id_cfg_view=>6, name=>'V6', nmetrics=>0 } ],
		cfg_views2metrics => [ { id_cfg_view=>5, id_metric=>101, id_device=>7 } ],
		alerts => [ { id_alert=>1, id_device=>7, mname=>'disk_mibhost-1' }, { id_alert=>2, id_device=>7, mname=>'mon_snmp' }, { id_alert=>3, id_device=>7, mname=>'' }, { id_alert=>4, id_device=>8, mname=>'icmp' } ],
		alerts_store => [ { id_alert=>11, id_device=>7, mname=>'disk_mibhost-1' }, { id_alert=>12, id_device=>7, mname=>'vieja' }, { id_alert=>13, id_device=>8, mname=>'icmp' } ],
		alerts_read => [ { id_ar=>1, id_metric=>101, id_device=>7 } ],
		cfg_notification2device => [ { id_cfg_notification=>1, id_device=>7, mname=>'disk_mibhost-1', hiid=>'a' }, { id_cfg_notification=>2, id_device=>7, mname=>'', hiid=>'none' },
											  { id_cfg_notification=>1, id_device=>8, mname=>'icmp', hiid=>'b' } ],
		cfg_notifications => [ { id_cfg_notification=>1 }, { id_cfg_notification=>2 } ],
		devices_custom_data => [ { id_dev=>7, columna1=>'x' } ],
		cfg_organizational_profile => [ { id_cfg_op=>1, descr=>'Global' }, { id_cfg_op=>3, descr=>'Tiendas' } ],
		cfg_devices2organizational_profile => [ { id_dev=>7, id_cfg_op=>1, cid=>'default' }, { id_dev=>7, id_cfg_op=>3, cid=>'default' }, { id_dev=>8, id_cfg_op=>1, cid=>'default' } ],
		tips => [ { id_tip=>1, id_ref=>'7', tip_type=>'id_dev', name=>'ficha' }, { id_tip=>2, id_ref=>'7', tip_type=>'id_alert_type', name=>'otra cosa' } ],
		prov_template_metrics => [ { id_template_metric=>11, id_dev=>7, subtype=>'disk_mibhost' }, { id_template_metric=>12, id_dev=>8, subtype=>'mon_icmp' } ],
		prov_template_metrics2iid => [ { id_tm2iid=>111, id_template_metric=>11, iid=>'1', status=>0 }, { id_tm2iid=>112, id_template_metric=>12, iid=>'ALL', status=>0 } ],
		device2features => [ { id_dev=>7, id_feature=>1, feature_type=>'x' } ],
		ticket => [ { id_ticket=>1, id_dev=>7, id_alert=>3 } ],
		prov_default_metrics2device => [ { id_default_metric=>1, id_dev=>7, subtype=>'disk_mibhost' }, { id_default_metric=>2, id_dev=>8, subtype=>'mon_icmp' } ],
		prov_default_apps2device => [ { id_dev=>7, id_monitor_app=>'a' } ],
		cfg_app2device => [ { aname=>'a', ip=>'10.1.1.10', id_dev=>7 } ],
		cfg_remote_alerts2device => [ { id_remote_alert=>1, target=>'10.1.1.10' }, { id_remote_alert=>1, target=>'*' } ],
		task2device => [ { name=>'t1', type=>'device', id_dev=>7, ip=>'10.1.1.10' }, { name=>'t1', type=>'device', id_dev=>8, ip=>'10.1.1.20' } ],
		device2credential => [ { id_dev=>7, id_credential=>1 } ],
		cfg_apptype2device => [ { id_dev=>7, apptype=>'app.generic' } ],
		cfg_views2remote_alerts => [ { id_cfg_view=>6, id_remote_alert=>1, id_dev=>7 } ],
		'cnm.work_snmp' => [ { id_w=>1, cid=>'default', id_dev=>7, mname=>'disk_mibhost-1' }, { id_w=>2, cid=>'default', id_dev=>7, mname=>'vieja' }, { id_w=>3, cid=>'default', id_dev=>8, mname=>'x' } ],
		'cnm.work_latency' => [ { id_w=>4, cid=>'default', id_dev=>7, mname=>'icmp' }, { id_w=>5, cid=>'default', id_dev=>8, mname=>'icmp' } ],
		'cnm.work_xagent' => [],
		# H4: these stay
		metric2vars => [ { id_dev=>7, mname=>'disk_mibhost-1' } ], events => [ { id_event=>1, id_dev=>7 } ], device2log => [ { id_dev=>7, tabname=>'vlogp_x' } ],
		cfg_host_types => [ { descr=>'Router' } ], devices_custom_types => [ { id=>1, descr=>'CAMPO' } ],
		(map { ($_ => []) } qw(cfg_devices2items cfg_monitor_analysis2device cfg_outside_correlation_rules prov_default_rules2device rule_prov2device devices_ip asset2proxy assets cfg_events2alerts)),
	};
}

my $tmp = tempdir(CLEANUP=>1);
$CNMControl::Kind::Device::TMP_WEB = $tmp;
my %calls;
sub ctx {
my ($t,%o)=@_;
	my $dbh = FakeDD->new($t, $o{fail});
	my $st = bless {}, 'FakeST';
	%calls = ();
	return { dbh=>$dbh, cid=>'default', rrd_dir=>$rrd, provision=>sub { return bless { st=>$st }, 'FakePV'; },
				export=>($o{export} || sub { return ([ { kind=>'device', name=>'sede-01', domain=>'local', ip=>'10.1.1.10', type=>'Router' } ], [ 'SNMP (version 2) no se exporta: la community no se escribe nunca' ], undef); }) };
}
package FakePV; sub istore { return $_[0]{st}; }
package FakeST; sub consolidate_work_tables { $calls{consolidate}++; die "sin motor\n" if ($calls{consolidate_fail}); return 1; }
package main;

my $ABS = { kind=>'device', ip=>'10.1.1.10', name=>'sede-01', domain=>'local', state=>'absent' };
sub mkplan { my ($ctx,@r)=@_; my ($bk,$e,$d) = validate_state({ version=>1, resources=>[ @r ] }); return (undef,$e) if (@$e); return (make_plan($ctx,$bk), []); }
my $LIM = { max_delete=>{ device=>1, metric=>50, view=>5 }, backup=>{ max_mb=>2048, min_free_pct=>0 } };
my $free = sub { return (10**12, 10**12); };

#=== validate ======================================================================
{
	my ($n,$e) = CNMControl::Kind::Device->validate({ %$ABS });
	ok($n && $n->{absent} && ! $e, 'absent: ip, name y domain');
	($n,$e) = CNMControl::Kind::Device->validate({ %$ABS, type=>'Router' });
	like($e, qr/con "state": "absent" no vale "type"/, 'absent con otra clave: error');
	($n,$e) = CNMControl::Kind::Device->validate({ %$ABS, state=>'borrar' });
	like($e, qr/state: "absent" o "present"/, 'state no valido');
	($n,$e) = CNMControl::Kind::Device->validate({ kind=>'device', ip=>'10.1.1.10', name=>'sede-01', state=>'absent' });
	like($e, qr/falta "domain"/, 'absent sin domain: error (H1: los tres)');
	($n,$e) = CNMControl::Kind::Device->validate({ %$ABS, name=>'sede 01' });
	like($e, qr/nombre no valido/, 'absent con un nombre no valido: error');
	my ($bk,$err) = validate_state({ version=>1, resources=>[ { %$ABS, _from_profile=>1 } ] });
	like("@$err", qr/solo desde un fichero con -f/, 'absent desde un perfil: error (B11)');
}

#=== H10: a state that deletes a device has only that ================================
{
	my ($bk,$err) = validate_state({ version=>1, resources=>[ { %$ABS }, { kind=>'metric', device=>'otro.local', subtype=>'mon_icmp' } ] });
	like("@$err", qr/borra un equipo .* solo lleva ese borrado: los otros 1 recursos/, 'H10: borrar un equipo y otro recurso en el mismo estado: error');
	($bk,$err) = validate_state({ version=>1, resources=>[ { %$ABS }, { kind=>'view', name=>'V5', state=>'absent' } ] });
	like("@$err", qr/solo lleva ese borrado/, 'H10: tambien con otro borrado');
	($bk,$err) = validate_state({ version=>1, resources=>[ { %$ABS } ] });
	is(scalar(@$err), 0, 'H10: el borrado solo, sin error');
	($bk,$err) = validate_state({ version=>1, resources=>[ { %$ABS }, { %$ABS, ip=>'10.1.1.20', name=>'otro' } ] });
	is(scalar(@$err), 0, 'H10: dos equipos que se borran no son "otro recurso" (los para el tope, H5)');
	($bk,$err) = validate_state({ version=>1, resources=>[ { %$ABS }, { kind=>'device', ip=>'10.1.1.10', name=>'sede-01', domain=>'local' } ] });
	like("@$err", qr/repetido con valores distintos/, 'borrar y declarar el mismo equipo: error');
}

#=== plan ==========================================================================
{
	my $t = data(); my $ctx = ctx($t);
	my ($p,$e) = mkplan($ctx, { %$ABS });
	is(scalar(@{$p->{errors}}), 0, 'plan sin errores') or diag explain $p->{errors};
	my ($x) = @{$p->{actions}};
	is($x->{op}, 'delete', 'una accion delete');
	is_deeply($x->{ids}, [ 101, 102, 103 ], 'sus tres metricas (tambien la inactiva)');
	is($x->{id_dev}, 7, 'su id_dev');
	like($x->{text}, qr/^sede-01\.local 10\.1\.1\.10 \(id_dev=7\): se borra, con 3 metricas de 1 equipo/, 'el texto dice el equipo y sus metricas');
	like($x->{text}, qr/plantilla 1, .*instancias de la plantilla 1/, 'el texto cuenta su plantilla');
	like($x->{text}, qr/alertas remotas 1, tareas 1, credenciales 1/, 'el texto cuenta lo que la consola deja (H2)');
	like($x->{text}, qr/alertas abiertas 1, alertas del historico 1, filas en avisos 1/, 'alertas, historico y avisos del equipo que no son de sus metricas');
	like($x->{text}, qr/se queda su historico .* \(\+ recarga de traps\)$/, 'dice que el historico se queda y la recarga de traps');
	unlike($x->{text}, qr/clave-/, 'el plan no muestra credenciales');
	is_deeply(delete_counts($p), { device=>1, metric=>3 }, 'BORRA: 1 equipo y sus 3 metricas (H5)');
	is(scalar(@{ check_deletes($p,$LIM) }), 0, 'dentro de los topes');
	my $ce = check_deletes($p, { max_delete=>{ device=>1, metric=>2 } });
	like("@$ce", qr/borra 3 metric y el tope .* es 2/, 'sus metricas cuentan para el tope de metric (H5)');
	like(plan_text($p), qr/BORRA: device en 1, metric en 3/, 'plan_text: BORRA');
}
{
	my $t = data(); my $ctx = ctx($t);
	my ($p) = mkplan($ctx, { %$ABS }, { %$ABS, ip=>'10.1.1.20', name=>'otro' });
	like("@{ check_deletes($p,$LIM) }", qr/borra 2 device y el tope .* es 1/, 'H5: tope de 1 equipo');
}

#=== H1: identity ==================================================================
{
	my $t = data(); my $ctx = ctx($t);
	my ($p) = mkplan($ctx, { %$ABS, name=>'sede-02' });
	like("@{$p->{errors}}", qr/la IP 10\.1\.1\.10 es de sede-01\.local \(id_dev=7\), no de sede-02\.local: no se borra/, 'H1: la IP es de otro nombre: error');
	($p) = mkplan($ctx, { %$ABS, domain=>'otro' });
	like("@{$p->{errors}}", qr/no de sede-01\.otro/, 'H1: otro dominio: error');
	($p) = mkplan($ctx, { %$ABS, name=>'SEDE-01' });
	is(scalar(@{$p->{errors}}), 0, 'H1: el nombre sin mayusculas, como la base');
	($p) = mkplan($ctx, { %$ABS, ip=>'10.9.9.9' });
	is(scalar(@{$p->{actions}}) + scalar(@{$p->{errors}}), 0, 'H1: un equipo que no existe no es un cambio');
	like("@{$p->{warnings}}", qr/no hay ningun equipo con la IP 10\.9\.9\.9, y sede-01\.local es de la IP 10\.1\.1\.10/, 'pero si su nombre es de otra IP, lo avisa');
	($p) = mkplan($ctx, { %$ABS, ip=>'10.9.9.9', name=>'nadie' });
	is(scalar(@{$p->{warnings}}) + scalar(@{$p->{actions}}), 0, 'ni IP ni nombre: sin cambios y sin avisos');
}

#=== H3 and other errors ===========================================================
{
	my $t = data(); push @{$t->{cfg_events2alerts}}, { id_cfg_event2alert=>1, id_dev=>7 }; push @{$t->{cfg_outside_correlation_rules}}, { id_dev=>8, mname=>'x', id_dev_correlated=>7 };
	my ($p) = mkplan(ctx($t), { %$ABS });
	like("@{$p->{errors}}", qr/tiene filas en cfg_events2alerts \(1\), cfg_outside_correlation_rules \(1\): no se saben borrar/, 'H3: filas en tablas vacias en produccion (tambien como id_dev_correlated): error');
	$t = data(); $t->{metrics}[2]{status}=3;
	($p) = mkplan(ctx($t), { %$ABS });
	like("@{$p->{errors}}", qr/1 metricas suyas las esta borrando cnm-watch/, 'metricas con status=3: error');
	$t = data(); $t->{metrics}[2]{type}='wbem';
	($p) = mkplan(ctx($t), { %$ABS });
	like("@{$p->{errors}}", qr/tiene metricas de tipo wbem \(1\), que no se saben borrar/, 'un tipo que MetricDelete no sabe: error');
	$t = data(); $t->{task2device}[0]{ip}='10.1.1.99';
	($p) = mkplan(ctx($t), { %$ABS });
	like("@{$p->{errors}}", qr/1 filas en task2device con otra IP/, 'task2device del equipo con otra IP: error');
	$t = data(); push @{$t->{devices}}, { %{$t->{devices}[0]}, id_dev=>9 };
	($p) = mkplan(ctx($t), { %$ABS });
	like("@{$p->{errors}}", qr/2 dispositivos con la IP/, 'dos equipos con la IP: error');
}
{
	# A device without metrics
	my $t = data(); $t->{metrics} = [ grep { $_->{id_dev} != 7 } @{$t->{metrics}} ];
	my ($p) = mkplan(ctx($t), { %$ABS });
	is(scalar(@{$p->{errors}}), 0, 'sin metricas: sin errores');
	like($p->{actions}[0]{text}, qr/se borra, con ninguna metrica/, 'sin metricas: el texto');
	is_deeply(delete_counts($p), { device=>1 }, 'sin metricas: no cuenta metric');
}

#=== backup (H7, H9) ===============================================================
my $out = tempdir(CLEANUP=>1);
sub slurp { my $f=shift; open(my $h,'<',$f) or return undef; local $/; my $c=<$h>; close $h; return $c; }
my ($bkp,$bkdir);
{
	my $t = data(); my $ctx = ctx($t);
	my ($p) = mkplan($ctx, { %$ABS });
	my ($s,$e) = backup_deletes($ctx,$p,"$out/b1",$LIM,$free);
	is($e, undef, 'copia sin error') or diag $e;
	my $sql = slurp("$out/b1/db.sql");
	my @ins = ($sql =~ /^INSERT INTO (\w+)/mg);
	is($ins[0], 'devices', 'db.sql: la fila de devices la primera');
	my ($idev) = grep { $ins[$_] eq 'metric2snmp' } 0..$#ins;
	ok($idev > 0, 'metric2snmp despues de devices');
	like($sql, qr/INSERT INTO devices \(.*`community`.*\) VALUES \(.*'clave-v2'.*\);/, 'H9: la fila de devices entera, con su community');
	like($sql, qr/'clave-wbem'/, 'H9: y su contrasena WBEM');
	like($sql, qr/INSERT INTO metric2snmp \(.*\) SELECT .*d\.community.* FROM devices d WHERE d\.id_dev=7;/, 'metric2snmp toma la community del equipo (G3)');
	my %n; $n{$_}++ foreach (@ins);
	is($n{prov_template_metrics2iid}, 1, 'su plantilla: solo las instancias de su plantilla');
	is($n{tips}, 1, 'tips: solo su ficha');
	is($n{alerts_store}, 2, 'historico: el de su metrica (MetricDelete) y el de una metrica que ya no esta');
	is($n{cfg_notification2device}, 2, 'avisos: la fila de su metrica y la del equipo, una vez cada una');
	is($n{task2device}, 1, 'task2device: la de su IP');
	is($n{cfg_remote_alerts2device}, 1, 'cfg_remote_alerts2device: la de su IP, no la de *');
	is($n{alerts}, undef, 'las alertas abiertas no van en db.sql');
	ok(! $n{metric2vars} && ! $n{events} && ! $n{device2log}, 'H4: historico y datos, no');
	my $al = slurp("$out/b1/alertas.sql");
	my @a = ($al =~ /^INSERT INTO alerts .*VALUES \((.*)\);$/mg);
	is(scalar(@a), 3, 'alertas.sql: las tres alertas del equipo (su metrica, mon_snmp y la del equipo), una vez');
	like($sql, qr/IF \(SELECT COUNT\(\*\) FROM devices WHERE id_dev=7\) <> 0 THEN/, 'comprueba que el id esta libre');
	like($sql, qr/IF \(SELECT COUNT\(\*\) FROM devices WHERE ip='10\.1\.1\.10'\) <> 0/, 'comprueba que la IP esta libre');
	like($sql, qr/LOWER\(CONCAT\(name,'\.',domain\)\)='sede-01\.local'\) <> 0/, 'comprueba que el nombre esta libre');
	unlike($sql, qr/FROM devices WHERE id_dev IN \(7\)\) <> 1/, 'no comprueba que el equipo existe (lo pone el mismo db.sql)');
	like($sql, qr/FROM cfg_notifications WHERE id_cfg_notification IN \(2\)\) <> 1/, 'comprueba el aviso del equipo');
	like($sql, qr/FROM cfg_views WHERE id_cfg_view IN \(6\)\) <> 1/, 'comprueba la vista de cfg_views2remote_alerts');
	like($sql, qr/FROM cfg_organizational_profile WHERE id_cfg_op IN \(1,3\)\) <> 2/, 'comprueba sus perfiles organizativos');
	my $st = decode_json(slurp("$out/b1/state.json"));
	is($st->{resources}[0]{kind}, 'device', 'state.json: su export');
	my $lee = slurp("$out/b1/LEEME.txt");
	like($lee, qr/con sus credenciales .* solo para root/, 'LEEME: avisa de las credenciales');
	like($lee, qr/cnm-watch haya quitado sus 3 metricas/, 'LEEME: esperar a cnm-watch');
	like($lee, qr/workset -c default -i 7; y la recarga del gestor de traps: echo 1 >> /, 'LEEME: workset y traps');
	like($lee, qr/Equipo, state\.json: SNMP \(version 2\) no se exporta/, 'LEEME: los avisos del export');
	my $man = decode_json(slurp("$out/b1/manifest.json"));
	unlike(slurp("$out/b1/manifest.json"), qr/clave-/, 'manifest.json sin credenciales');
	is($man->{deleted}[0]{id_dev}, 7, 'manifest: el equipo');
	is((stat("$out/b1/db.sql"))[2] & 07777, 0600, 'db.sql 0600');
	is((stat("$out/b1"))[2] & 07777, 0700, 'la copia 0700');
	($bkp,$bkdir) = ($p, "$out/b1");
}
{
	my $t = data(); my $ctx = ctx($t, export=>sub { return (undef,undef,'no hay ningun dispositivo'); });
	my ($p) = mkplan($ctx, { %$ABS });
	my ($s,$e) = backup_deletes($ctx,$p,"$out/b2",$LIM,$free);
	like(slurp("$out/b2/LEEME.txt"), qr/no hay state\.json para crearlo de nuevo/, 'sin export: LEEME lo dice');
	$t = data(); $t->{metric2snmp}[0]{community}='otra'; $ctx = ctx($t);
	($p) = mkplan($ctx, { %$ABS });
	($s,$e) = backup_deletes($ctx,$p,"$out/b3",$LIM,$free);
	like($e, qr/no tiene la community o la version de su equipo/, 'metric2snmp que no es la del equipo: error y no se borra nada');
}

#=== apply =========================================================================
{
	my $t = data(); my $ctx = ctx($t);
	my ($p) = mkplan($ctx, { %$ABS });
	my $bk = tempdir(CLEANUP=>1).'/bk'; mkdir $bk;
	$ctx->{backup_dir} = $bk;
	unlink "$tmp/syslog.reload";
	my $e = apply_plan($ctx,$p);
	is_deeply($e, [], 'apply sin errores') or diag explain $e;
	my $T = $ctx->{dbh}{t};
	is(scalar(grep { $_->{id_dev} == 7 } @{$T->{devices}}), 0, 'el equipo ya no esta');
	is(scalar(grep { $_->{id_dev} == 8 } @{$T->{devices}}), 1, 'el otro sigue');
	is_deeply([ map { "$_->{id_metric}:$_->{status}" } grep { $_->{id_dev} == 7 } @{$T->{metrics}} ], [ '101:3', '102:3', '103:3' ], 'sus metricas, status=3 (cnm-watch las quita)');
	foreach my $tb (qw(devices_custom_data device2features ticket prov_default_apps2device cfg_app2device device2credential cfg_apptype2device cfg_views2remote_alerts)) {
		is(scalar(grep { $_->{id_dev} == 7 } @{$T->{$tb}}), 0, "$tb: sin filas del equipo");
	}
	is(scalar(@{$T->{prov_default_metrics2device}}), 1, 'prov_default_metrics2device: queda la del otro');
	is_deeply([ map { $_->{id_cfg_op} } @{$T->{cfg_devices2organizational_profile}} ], [ 1 ], 'perfiles: queda el del otro');
	is_deeply([ map { $_->{id_template_metric} } @{$T->{prov_template_metrics}} ], [ 12 ], 'plantilla: queda la del otro');
	is_deeply([ map { $_->{id_tm2iid} } @{$T->{prov_template_metrics2iid}} ], [ 112 ], 'instancias de plantilla: queda la del otro');
	is_deeply([ map { $_->{tip_type} } @{$T->{tips}} ], [ 'id_alert_type' ], 'tips: solo su ficha');
	is_deeply([ map { $_->{target} } @{$T->{cfg_remote_alerts2device}} ], [ '*' ], 'cfg_remote_alerts2device: la de su IP');
	is_deeply([ map { $_->{id_dev} } @{$T->{task2device}} ], [ 8 ], 'task2device: la de su IP');
	is_deeply([ map { $_->{id_device} } @{$T->{alerts}} ], [ 8 ], 'alerts: todas las del equipo');
	is_deeply([ map { $_->{id_device} } @{$T->{alerts_store}} ], [ 8 ], 'alerts_store: todas las del equipo');
	is_deeply([ map { $_->{id_device} } @{$T->{cfg_notification2device}} ], [ 8 ], 'avisos: todas las filas del equipo');
	is(scalar(@{$T->{metric2snmp}}), 0, 'metric2snmp');
	is_deeply([ map { $_->{id_metric} } @{$T->{metric2latency}} ], [ 201 ], 'metric2latency: queda la del otro');
	is(scalar(@{$T->{metric2agent}}), 0, 'metric2agent');
	is(scalar(@{$T->{alerts_read}}), 0, 'alerts_read de sus metricas');
	is(scalar(@{$T->{cfg_views2metrics}}), 0, 'cfg_views2metrics'); is($T->{cfg_views}[0]{nmetrics}, 0, 'nmetrics de la vista, contado otra vez');
	is_deeply([ map { $_->{id_dev} } @{$T->{'cnm.work_snmp'}}, @{$T->{'cnm.work_latency'}} ], [ 8, 8 ], 'tablas de trabajo: todas las del equipo (tambien la vieja)');
	is(scalar(@{$T->{metric2vars}}) + scalar(@{$T->{events}}) + scalar(@{$T->{device2log}}), 3, 'H4: historico y datos, intactos');
	is(scalar(@{$T->{cfg_notifications}}), 2, 'los avisos siguen');
	ok(! -e "${rrd}f101.rrd" && ! -e "${rrd}f102.rrd", 'sus RRD ya no estan');
	ok(-s "$bk/rrd/f101.rrd.gz" && -s "$bk/rrd/f102.rrd.gz", 'y estan comprimidos en la copia');
	is(scalar(grep { -e $_ } glob("${rrd}*.removed-*")), 0, 'sin restos .removed');
	is($calls{consolidate}, 1, 'workset -f: una vez');
	is(slurp("$tmp/syslog.reload"), '1', 'H8: la recarga del gestor de traps');
	is($ctx->{dbh}{commits}, 1, 'una transaccion');
	my $p2 = make_plan(ctx($T), (validate_state({ version=>1, resources=>[ { %$ABS } ] }))[0]);
	is(scalar(@{$p2->{actions}}) + scalar(@{$p2->{errors}}) + scalar(@{$p2->{warnings}}), 0, 'el plan otra vez: sin cambios');
}

#=== apply: preconditions and failures ==============================================
sub applied { my ($t,$mut,%o)=@_; my $ctx = ctx($t, %o); my ($p) = mkplan($ctx, { %$ABS }); $mut->($ctx->{dbh}{t}) if ($mut); my $bk = tempdir(CLEANUP=>1); mkdir "$bk/b"; $ctx->{backup_dir}="$bk/b"; return ($ctx, apply_plan($ctx,$p)); }
{
	unlink "$tmp/syslog.reload";
	my ($ctx,$e) = applied(data(), sub { $_[0]{devices}[0]{name}='sede-99'; });
	like("@$e", qr/ahora es sede-99\.local 10\.1\.1\.10; ha cambiado desde el plan/, 'otro nombre desde el plan: error');
	like("@$e", qr/deshecho, no se ha borrado nada/, 'y deshecho');
	is(scalar(grep { $_->{id_dev} == 7 } @{$ctx->{dbh}{t}{metrics}}), 3, 'sus metricas siguen');
	is($ctx->{dbh}{t}{metrics}[0]{status}, 0, 'y activas');
	ok(-e "${rrd}f101.rrd", 'su RRD sigue en su sitio');
	is(scalar(grep { $_->{id_dev} == 7 } @{$ctx->{dbh}{t}{'cnm.work_snmp'}}), 2, 'deshecho: sus filas de las tablas de trabajo siguen');
	ok(! $calls{consolidate}, 'deshecho: ni workset -f');
	ok(! -e "$tmp/syslog.reload", 'deshecho: ni recarga de traps');
	($ctx,$e) = applied(data(), sub { push @{$_[0]{metrics}}, { id_metric=>104, id_dev=>7, name=>'nueva', type=>'latency', status=>0 }; });
	like("@$e", qr/sus metricas han cambiado despues del plan/, 'una metrica nueva desde el plan: error');
	($ctx,$e) = applied(data(), sub { $_[0]{metrics}[1]{status}=3; });
	like("@$e", qr/sus metricas han cambiado despues del plan/, 'una metrica que cnm-watch borra desde el plan: error');
	($ctx,$e) = applied(data(), sub { push @{$_[0]{devices_ip}}, { id_dev=>7, ip=>'1.1.1.1' }; });
	like("@$e", qr/ahora tiene filas en devices_ip/, 'H3 desde el plan: error');
	($ctx,$e) = applied(data(), sub { @{$_[0]{devices}} = grep { $_->{id_dev} != 7 } @{$_[0]{devices}}; });
	like("@$e", qr/ya no existe/, 'el equipo ya no esta: error');
	($ctx,$e) = applied(data(), undef, fail=>{ '^DELETE FROM devices WHERE'=>1 });
	like("@$e", qr/deshecho, no se ha borrado nada/, 'un fallo al final: deshecho');
	is(scalar(@{$ctx->{dbh}{t}{prov_template_metrics2iid}}), 2, 'y su plantilla sigue');
	ok(-e "${rrd}f101.rrd" && -e "${rrd}f102.rrd", 'y sus RRD en su sitio');
	is($ctx->{dbh}{rollbacks}, 1, 'rollback');
	($ctx,$e) = applied(data(), undef, fail=>{ '^DELETE FROM cnm\.work_snmp WHERE id_dev'=>1 });
	like("@$e", qr/borrado, pero quedan sus filas en las tablas de trabajo .* Ejecutar: mysql -e "DELETE FROM cnm\.work_snmp WHERE id_dev=7;/, 'tablas de trabajo despues del commit: dice que hacer');
	is(scalar(grep { $_->{id_dev} == 7 } @{$ctx->{dbh}{t}{devices}}), 0, 'el equipo ya esta borrado');
	%calls = (consolidate_fail=>1);
	{
		my $t = data(); my $c2 = ctx($t); $calls{consolidate_fail}=1; my ($p) = mkplan($c2, { %$ABS }); my $bk = tempdir(CLEANUP=>1); $c2->{backup_dir}=$bk;
		my $e2 = apply_plan($c2,$p);
		like("@$e2", qr/los crawlers no han vuelto a leer su trabajo \(sin motor\)\. Ejecutar: \/opt\/crawler\/bin\/workset -c default -f/, 'workset -f que falla: dice que hacer');
	}
	{
		my $t = data(); my $c2 = ctx($t); my ($p) = mkplan($c2, { %$ABS }); my $bk = tempdir(CLEANUP=>1); $c2->{backup_dir}=$bk;
		local $CNMControl::Kind::Device::TMP_WEB = "$tmp/no-existe";
		my $e2 = apply_plan($c2,$p);
		like("@$e2", qr/no se ha pedido la recarga del gestor de traps .* Ejecutar: echo 1 >> /, 'recarga de traps que falla: dice que hacer');
	}
}

done_testing();
