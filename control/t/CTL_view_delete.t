#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of deleting a view (20261209-cnmcontrol-0004; PROY-CNM-cnm-control-Diseno §3.17,
# decisions V1 to V4 of 14-dic-2026):
#   { "kind": "view", "name": "...", "state": "absent" }
# By its name. As 'delete_views' of the console (cfg_views, cfg_views2metrics, cfg_views2views
# both ways, cfg_user2view) and what it leaves (cfg_views2remote_alerts, cfg_views2items, the
# search store caches); its subviews without that parent, with a warning; its parent's
# nsubviews counted again; a view with rules, an error. Copy in db.sql.
#
#   cd /opt/cnm/control && perl t/CTL_view_delete.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Storable;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(validate_state make_plan apply_plan);
use CNMControl::Kind::View;
use CNMControl::Kind::Metric;

#--- A database of the tables of the views --------------------------------------------
package FakeV;
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub quote { my ($s,$v)=@_; $v =~ s/'/''/g; return "'$v'"; }
sub _r { my ($t,$tb)=@_; return $t->{$tb} ||= []; }
sub _row { my ($r,$cols,$slice)=@_; return $slice ? { map { ($_ => $r->{$_}) } @$cols } : [ @{$r}{@$cols} ]; }
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my $sl = $attr && $attr->{Slice}; my @r;
	if ($q eq 'SELECT id_cfg_view,name,type,itil_type,global,ruled,live_metric,sla,cid,cid_ip FROM cfg_views WHERE cid=? AND name=?') {
		@r = map { _row($_, [qw(id_cfg_view name type itil_type global ruled live_metric sla cid cid_ip)], $sl) } grep { $_->{cid} eq $b[0] && lc($_->{name}) eq lc($b[1]) } @{_r($t,'cfg_views')}; }
	elsif ($q eq 'SELECT id_cfg_view,id_cfg_subview FROM cfg_views2views WHERE cid_view=? AND cid_subview=?') {
		@r = map { [ $_->{id_cfg_view}, $_->{id_cfg_subview} ] } grep { $_->{cid_view} eq $b[0] && $_->{cid_subview} eq $b[1] } @{_r($t,'cfg_views2views')}; }
	elsif ($q eq 'SELECT id_cfg_view,name FROM cfg_views WHERE cid=?') { @r = map { [ $_->{id_cfg_view}, $_->{name} ] } grep { $_->{cid} eq $b[0] } @{_r($t,'cfg_views')}; }
	elsif ($q eq 'SELECT name FROM cfg_views_types') { @r = map { [ $_ ] } qw(Sedes Tiendas); }
	elsif ($q eq 'SELECT id_user,login_name FROM cfg_user2view WHERE id_cfg_view=? AND cid=? AND cid_ip=?') {
		@r = map { [ $_->{id_user}, $_->{login_name} ] } grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_user2view')}; }
	elsif ($q =~ /^SELECT \* FROM (\w+) WHERE (.*)$/) { my ($tb,$w)=($1,$2);
		@r = map { +{ %$_ } } grep { _match($_,$w,[@b]) } @{_r($t,$tb)}; }
	elsif ($q eq 'SELECT DISTINCT id_user FROM cfg_user2view WHERE id_cfg_view=? ORDER BY 1') { my %u; $u{$_->{id_user}}=1 foreach (grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_user2view')}); @r = map { [ $_ ] } sort { $a <=> $b } keys %u; }
	elsif ($q eq 'SELECT DISTINCT id_metric FROM cfg_views2metrics WHERE id_cfg_view=? ORDER BY 1') { my %u; $u{$_->{id_metric}}=1 foreach (grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_views2metrics')}); @r = map { [ $_ ] } sort { $a <=> $b } keys %u; }
	elsif ($q eq 'SELECT login_name FROM cfg_user2view WHERE id_cfg_view=? ORDER BY login_name') { @r = map { [ $_->{login_name} ] } sort { $a->{login_name} cmp $b->{login_name} } grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_user2view')}; }
	elsif ($q eq 'SELECT id_cfg_subview FROM cfg_views2views WHERE id_cfg_view=? AND cid_view=? AND cid_subview=? ORDER BY 1 FOR UPDATE') { @r = map { [ $_ ] } sort { $a <=> $b } map { $_->{id_cfg_subview} } grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_views2views')}; }
	elsif ($q eq 'SELECT id_cfg_view FROM cfg_views2views WHERE id_cfg_subview=? AND cid_view=? AND cid_subview=? ORDER BY 1 FOR UPDATE') { @r = map { [ $_ ] } sort { $a <=> $b } map { $_->{id_cfg_view} } grep { $_->{id_cfg_subview} == $b[0] } @{_r($t,'cfg_views2views')}; }
	else { die "query not simulated: $q"; }
	return \@r;
}
sub _match {
my ($row,$w,$b)=@_;
	return ($row->{id_cfg_view} // '') eq $b->[0] if ($w eq 'id_cfg_view=?');
	if ($w =~ /^\(id_cfg_view=\? AND id_cfg_subview NOT IN \(([\d,]+)\)\) OR \(id_cfg_subview=\? AND id_cfg_view NOT IN \(([\d,]+)\)\)$/) {
		my %l1 = map { $_=>1 } split(/,/,$1); my %l2 = map { $_=>1 } split(/,/,$2);
		return (($row->{id_cfg_view} == $b->[0]) && ! $l1{$row->{id_cfg_subview}}) || (($row->{id_cfg_subview} == $b->[1]) && ! $l2{$row->{id_cfg_view}}); }
	die "condition not simulated: $w";
}
sub selectrow_array {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q =~ /^SELECT COUNT\(\*\) FROM (\w+) WHERE id_cfg_view=\?$/) { return scalar grep { $_->{id_cfg_view} == $b[0] } @{_r($t,$1)}; }
	if ($q eq 'SELECT name FROM cfg_views WHERE id_cfg_view=?') { my ($v) = grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_views')}; return $v ? ($v->{name}) : (); }
	if ($q eq 'SELECT count(DISTINCT a.id_cfg_subview) FROM cfg_views2views a WHERE a.id_cfg_view=?') { my %u; $u{$_->{id_cfg_subview}}=1 foreach (grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_views2views')}); return scalar keys %u; }
	die "query not simulated: $q";
}
sub selectrow_hashref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q eq 'SELECT id_user,login_name FROM cfg_users WHERE login_name=?') { my ($u) = grep { lc($_->{login_name}) eq lc($b[0]) } @{_r($t,'cfg_users')}; return $u ? { %$u } : undef; }
	if ($q eq 'SELECT type,itil_type,global,ruled,live_metric,sla FROM cfg_views WHERE id_cfg_view=?') { my ($v) = grep { $_->{id_cfg_view} == $b[0] } @{_r($t,'cfg_views')}; return $v ? { %$v } : undef; }
	if ($q eq 'SELECT name FROM cfg_views WHERE id_cfg_view=? AND cid=? AND cid_ip=? FOR UPDATE') { my ($v) = grep { $_->{id_cfg_view} == $b[0] && $_->{cid} eq $b[1] && $_->{cid_ip} eq $b[2] } @{_r($t,'cfg_views')}; return $v ? { name=>$v->{name} } : undef; }
	die "query not simulated: $q";
}
sub do {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	die "simulated failure: $q\n" if ($t->{fail_do} && index($q,$t->{fail_do}) >= 0);
	if ($q eq 'DELETE FROM cfg_views WHERE id_cfg_view=? AND cid=? AND cid_ip=?') { $t->{cfg_views} = [ grep { $_->{id_cfg_view} != $b[0] } @{_r($t,'cfg_views')} ]; }
	elsif ($q eq 'DELETE FROM cfg_views2views WHERE (id_cfg_view=?) OR (id_cfg_subview=?)') { $t->{cfg_views2views} = [ grep { $_->{id_cfg_view} != $b[0] && $_->{id_cfg_subview} != $b[1] } @{_r($t,'cfg_views2views')} ]; }
	elsif ($q =~ /^DELETE FROM (\w+) WHERE id_cfg_view=\?( AND cid=\? AND cid_ip=\?)?$/) { my $tb=$1; $t->{$tb} = [ grep { $_->{id_cfg_view} != $b[0] } @{_r($t,$tb)} ]; }
	elsif ($q eq 'UPDATE cfg_views SET nsubviews=? WHERE id_cfg_view=?') { $_->{nsubviews}=$b[0] foreach (grep { $_->{id_cfg_view} == $b[1] } @{_r($t,'cfg_views')}); }
	else { die "do not simulated: $q"; }
	return 1;
}
sub begin_work { $_[0]{saved}=Storable::dclone($_[0]{t}); }
sub commit     { }
sub rollback   { %{$_[0]{t}} = %{$_[0]{saved}}; }
my %PK = (cfg_views=>'id_cfg_view');
my %UK = (cfg_views2views=>[qw(id_cfg_view id_cfg_subview)]);
sub _count {
my ($t,$tb,$w)=@_;
	if ($w =~ /^(\w+) IN \(([\d,]+)\)$/) { my ($c,$l)=($1,$2); my %i=map{$_=>1} split(/,/,$l); return scalar grep { $i{$_->{$c}} } @{_r($t,$tb)}; }
	if ($w =~ /^id_cfg_view=(\d+)$/) { return scalar grep { $_->{id_cfg_view} == $1 } @{_r($t,$tb)}; }
	if ($w =~ /^cid='([^']*)' AND name='((?:[^']|'')*)'$/) { my ($c,$n)=($1,$2); $n =~ s/''/'/g; return scalar grep { $_->{cid} eq $c && lc($_->{name}) eq lc($n) } @{_r($t,$tb)}; }
	die "check not simulated: $tb WHERE $w";
}
sub run_sql {
my ($t0,$sql)=@_;
	my $t = Storable::dclone($t0);
	my $v = qr/(?:NULL|'(?:[^']|'')*')/;
	foreach my $l (split(/\n/, $sql)) {
		next if ($l =~ /^(--|SET NAMES|START TRANSACTION|COMMIT|DELIMITER|BEGIN NOT ATOMIC|END\/\/)/ || $l eq '');
		if ($l =~ /^  IF \(SELECT COUNT\(\*\) FROM ([\w.]+) WHERE (.*)\) <> (\d+) THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '(.*)'; END IF;$/) {
			die "ERROR 1644 (45000): $4\n" if (_count($t,$1,$2) != $3); next;
		}
		if ($l =~ /^INSERT INTO ([\w.]+) \((.*?)\) VALUES \((.*)\);$/) {
			my ($tb,$c,$vs)=($1,$2,$3);
			my @c = map { s/`//gr } split(/,/,$c);
			my @v = map { $_ eq 'NULL' ? undef : (s/^'|'$//gr =~ s/''/'/gr) } ($vs =~ /($v)(?:,|$)/g);
			die "columns ".scalar(@c)." values ".scalar(@v).": $l" if (@c != @v);
			my %r; @r{@c}=@v;
			die "duplicate $tb" if ($PK{$tb} && grep { "$_->{$PK{$tb}}" eq "$r{$PK{$tb}}" } @{_r($t,$tb)});
			die "duplicate key $tb" if ($UK{$tb} && grep { my $x=$_; ! grep { "$x->{$_}" ne "$r{$_}" } @{$UK{$tb}} } @{_r($t,$tb)});
			push @{$t->{$tb}}, \%r; next;
		}
		if ($l =~ /^UPDATE cfg_views SET nsubviews=\(SELECT COUNT\(DISTINCT a\.id_cfg_subview\) FROM cfg_views2views a WHERE a\.id_cfg_view=(\d+)\) WHERE id_cfg_view=(\d+);$/) {
			my %u; $u{$_->{id_cfg_subview}}=1 foreach (grep { $_->{id_cfg_view} == $1 } @{_r($t,'cfg_views2views')});
			$_->{nsubviews} = scalar keys %u foreach (grep { $_->{id_cfg_view} == $2 } @{_r($t,'cfg_views')}); next;
		}
		die "sql not simulated: $l";
	}
	%$t0 = %$t;
}

#--- Test --------------------------------------------------------------------------
package main;
sub slurp { my $p=shift; open(my $fh,'<:raw',$p) or return undef; local $/; return <$fh>; }
sub vw { my %x=@_; return { type=>'Sedes', itil_type=>1, global=>0, ruled=>0, live_metric=>0, sla=>0, cid=>'default', cid_ip=>'10.0.0.1', nsubviews=>0, nmetrics=>0, %x }; }
sub l2 { my ($p,$c)=@_; return { id_cfg_view=>$p, id_cfg_subview=>$c, cid_view=>'default', cid_ip_view=>'10.0.0.1', cid_subview=>'default', cid_ip_subview=>'10.0.0.1' }; }
sub base {
	return {
		cfg_views => [ vw(id_cfg_view=>1, name=>'Sedes', nsubviews=>2), vw(id_cfg_view=>2, name=>"Sede O'Vieja", nsubviews=>2, nmetrics=>2),
						  vw(id_cfg_view=>3, name=>'Sede Hija A'), vw(id_cfg_view=>4, name=>'Sede Hija B'), vw(id_cfg_view=>5, name=>'Sede Madrid'),
						  vw(id_cfg_view=>6, name=>'Con reglas', ruled=>1) ],
		cfg_views2views => [ l2(1,2), l2(1,5), l2(2,3), l2(2,4) ],
		cfg_users => [ { id_user=>10, login_name=>'noc' }, { id_user=>11, login_name=>'operador1' } ],
		cfg_user2view => [ { id_cfg_view=>2, id_user=>10, cid=>'default', cid_ip=>'10.0.0.1', login_name=>'noc' }, { id_cfg_view=>2, id_user=>11, cid=>'default', cid_ip=>'10.0.0.1', login_name=>'operador1' },
								 { id_cfg_view=>5, id_user=>10, cid=>'default', cid_ip=>'10.0.0.1', login_name=>'noc' } ],
		cfg_views2metrics => [ { id_cfg_view=>2, id_metric=>101, id_device=>1 }, { id_cfg_view=>2, id_metric=>102, id_device=>1 }, { id_cfg_view=>5, id_metric=>101, id_device=>1 } ],
		cfg_views2remote_alerts => [ { id_cfg_view=>2, id_remote_alert=>7, id_dev=>1 } ],
		cfg_views2items => [ { id_cfg_view=>2, item=>'summary', graph=>1, size=>'50%' } ],
		search_store2cfg_views2metrics => [ { id_cfg_view=>2, id_metric=>101 } ],
		search_store2cfg_views2remote_alerts => [],
		cfg_viewsruleset => [ { id_cfg_viewsruleset=>1, id_cfg_view=>6 } ],
		view_alerts => [],
		metrics => [ { id_metric=>101 }, { id_metric=>102 } ],
	};
}
sub ctx { my ($t,%x)=@_; return { dbh=>FakeV->new($t), cid=>'default', cache=>{}, pending=>{}, %x }; }
sub xplan { my ($t,$res,%x)=@_; my ($bk,$err) = validate_state({ version=>1, resources=>$res }); die "invalid: @$err" if (@$err); my $c=ctx($t,%x); return (make_plan($c,$bk),$c); }
sub errs { my $p=shift; return join("\n", @{$p->{errors}}, @{$p->{derived}||[]}); }
sub ab { return { kind=>'view', name=>$_[0], state=>'absent' }; }
my $LIM = { max_delete=>{ view=>5 }, backup=>{ max_mb=>2048, min_free_pct=>20 } };
my $OLD = "Sede O'Vieja";

#--- validate ----------------------------------------------------------------------
{
	my $v = sub { my ($n,$e) = CNMControl::Kind::View->validate($_[0]); return $e // ''; };
	is($v->(ab('X')), '', 'absent con el nombre: valido');
	like($v->({ %{ab('X')}, parent=>'Y' }), qr/con "state": "absent" no vale "parent" \(solo el nombre\)/, 'absent con padre: error');
	like($v->({ %{ab('X')}, create=>JSON::true }), qr/no vale "create"/, 'absent con create: error');
	like($v->({ %{ab('X')}, state=>'borrar' }), qr/state: "absent" o "present"/, 'state desconocido: error');
	my ($bk,$e) = validate_state({ version=>1, resources=>[ { %{ab('X')}, _from_profile=>1 } ] });
	like(join(' ',@$e), qr/borrar \("state": "absent"\) solo desde un fichero con -f/, 'absent desde un perfil: error');
	($bk,$e) = validate_state({ version=>1, resources=>[ ab('X'), { kind=>'view', name=>'x', users=>['noc'] } ] });
	like(join(' ',@$e), qr/la vista se borra \("state": "absent"\) y se usa en el mismo estado: son dos pasos/, 'borrarla y usarla en el mismo estado: error');
	($bk,$e) = validate_state({ version=>1, resources=>[ ab('X'), { kind=>'view', name=>'X' } ] });
	like(join(' ',@$e), qr/son dos pasos/, '... tambien como referencia');
	($bk,$e) = validate_state({ version=>1, resources=>[ ab('X'), ab('x') ] });
	is(join(' ',@$e), '', 'la misma vista borrada dos veces: una');
}

#--- plan ------------------------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, [ ab(lc $OLD) ]);
	is(errs($p), '', 'absent: sin errores');
	my $x = $p->{actions}[0];
	is(join('|', $x->{op}, $x->{id}, join(',',@{$x->{parents}}), join(',',@{$x->{children}})), 'delete|2|1|3,4', '... la vista 2, con su padre 1 y sus subvistas 3 y 4 (por su nombre, sin mayusculas)');
	is($x->{text}, "\"$OLD\": se borra, con sus filas de 2 metricas, 2 usuarios, 1 alerta remota y 1 elemento de su panel (las metricas y los usuarios se quedan); sale de \"Sedes\"; 2 subvistas sin este padre", '... el plan lo dice');
	like(join(' ',@{$p->{warnings}}), qr/"\Q$OLD\E": sus subvistas se quedan sin este padre, como en la consola: "Sede Hija A", "Sede Hija B"/, '... y avisa de las subvistas (V3)');
	is_deeply(CNMControl::Core::delete_counts($p), { view=>1 }, 'cuenta 1 para el tope de view');
	like(join(' ',@{CNMControl::Core::check_deletes($p,{ max_delete=>{ view=>0 } },undef)}), qr/borra 1 view y el tope/, '... por encima del tope: error');
	($p) = xplan($t, [ ab('No Existe') ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'una vista que no existe: sin cambios');
	($p) = xplan($t, [ ab('Con reglas') ]);
	like(errs($p), qr/"Con reglas" tiene reglas \(1 en cfg_viewsruleset, 0 en view_alerts\): borrar una vista con reglas, no se sabe/, 'una vista con reglas: error');
	($p) = xplan($t, [ ab($OLD), { kind=>'view', name=>'Sede Madrid', parent=>$OLD } ]);
	like(errs($p), qr/la vista padre '\Q$OLD\E' se borra en este estado: son dos pasos/, 'ponerle una subvista en el mismo estado: error');
	($p) = xplan($t, [ ab('Sede Madrid') ]);
	is($p->{actions}[0]{text}, '"Sede Madrid": se borra, con sus filas de 1 metrica, 1 usuario, 0 alertas remotas y 0 elementos de su panel (las metricas y los usuarios se quedan); sale de "Sedes"', 'una vista sin subvistas: sin aviso');
	is(scalar(@{$p->{warnings}}), 0, '... ninguno');
	# A metric that puts itself in a view this state deletes: two steps
	my ($acc,$err) = CNMControl::Kind::Metric->diff({ kind=>'metric', device=>'srv-01.local', subtype=>'w_mon_tcp-1', instances=>'ALL', views=>[ lc $OLD ] },
		{ cat=>{ type=>'latency', cfg=>1 }, dev_ids=>[1], views=>{}, info=>{} }, { deleted_view=>{ lc($OLD) => $OLD }, pending=>{}, gone=>{} });
	like(join(' ',@$err), qr/la vista '\Q$OLD\E' se borra en este estado: son dos pasos/, 'una metrica que se pone en una vista que se borra: error');
}

#--- copy, delete, restore -------------------------------------------------------------------
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, [ ab($OLD) ]);
	my $bd = tempdir(CLEANUP=>1);
	my ($sum,$be) = CNMControl::Core::backup_deletes($c,$p,"$bd/backup",$LIM, sub { return (50e9, 84e9); });
	is($be // '', '', 'copia: sin errores');
	my $sql = slurp("$bd/backup/db.sql");
	if ($ENV{CTL_KEEP_SQL4}) { open(my $kf,'>:raw',$ENV{CTL_KEEP_SQL4}); print $kf $sql; close($kf); }
	like($sql, qr/^INSERT INTO cfg_views \(.*'Sede O''Vieja'/m, 'db.sql: la vista (con su comilla)');
	is(scalar(() = $sql =~ /^INSERT INTO cfg_views2views /mg), 3, '... sus tres enlaces (su padre y sus dos subvistas)');
	like($sql, qr/^INSERT INTO cfg_user2view .*\n(?:.*\n)*INSERT INTO cfg_views2metrics .*\n(?:.*\n)*INSERT INTO cfg_views2remote_alerts .*\n(?:.*\n)*INSERT INTO cfg_views2items /m, '... sus usuarios, metricas, alertas remotas y panel');
	like($sql, qr/^UPDATE cfg_views SET nsubviews=\(SELECT COUNT\(DISTINCT a\.id_cfg_subview\) FROM cfg_views2views a WHERE a\.id_cfg_view=1\) WHERE id_cfg_view=1;$/m, '... y vuelve a contar las subvistas de su padre');
	like($sql, qr/FROM cfg_views WHERE id_cfg_view=2\) <> 0 .*el id de la vista 2 ya lo tiene otra/, 'db.sql comprueba: el id libre');
	like($sql, qr/FROM cfg_views WHERE cid='default' AND name='Sede O''Vieja'\) <> 0 .*ya hay otra vista con su nombre/, '... el nombre libre');
	like($sql, qr/FROM cfg_views WHERE id_cfg_view IN \(1,3,4\)\) <> 3 /, '... su padre y sus subvistas');
	like($sql, qr/FROM cfg_users WHERE id_user IN \(10,11\)\) <> 2 /, '... sus usuarios');
	like($sql, qr/FROM metrics WHERE id_metric IN \(101,102\)\) <> 2 /, '... sus metricas');
	my $st = JSON->new->decode(slurp("$bd/backup/state.json"));
	is(JSON->new->canonical->encode($st->{resources}), '[{"create":true,"fields":{"global":0,"itil_type":1,"type":"Sedes"},"kind":"view","name":"Sede O\'Vieja","parent":"Sedes","users":["noc","operador1"]}]',
		'state.json: la vista, su padre y sus usuarios');
	my ($ns,$ne) = validate_state({ version=>1, resources=>$st->{resources} });
	is(join(' ',@$ne), '', '... y es un estado valido');
	like(slurp("$bd/backup/LEEME.txt"), qr/sin sus metricas ni sus subvistas/, 'LEEME: lo que state.json no crea');

	$c->{backup_dir} = "$bd/backup";
	my $e = apply_plan($c,$p);
	is_deeply($e, [], 'aplica');
	is(join(',', map { $_->{id_cfg_view} } @{$t->{cfg_views}}), '1,3,4,5,6', '... la vista, fuera');
	is(join(',', map { "$_->{id_cfg_view}>$_->{id_cfg_subview}" } @{$t->{cfg_views2views}}), '1>5', '... sus enlaces (sus subvistas, sin padre)');
	is(join(',', map { scalar(@{$t->{$_}}) } qw(cfg_user2view cfg_views2metrics cfg_views2remote_alerts cfg_views2items search_store2cfg_views2metrics)), '1,1,0,0,0', '... sus filas; las de la otra vista, igual');
	is(join(',', map { "$_->{id_cfg_view}=$_->{nsubviews}" } grep { $_->{id_cfg_view} == 1 } @{$t->{cfg_views}}), '1=1', '... y su padre con una subvista menos');
	is(scalar(@{$t->{metrics}}).'|'.scalar(@{$t->{cfg_users}}), '2|2', '... las metricas y los usuarios se quedan');
	my $p2 = make_plan(ctx($t), validate_state({ version=>1, resources=>[ ab($OLD) ] }));
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', 'el plan repetido: sin cambios');

	FakeV::run_sql($t, $sql);
	delete $orig->{search_store2cfg_views2metrics}; delete $t->{search_store2cfg_views2metrics};
	my $norm = sub { my $x = Storable::dclone(shift); foreach my $tb (keys %$x) { next if (ref($x->{$tb}) ne 'ARRAY');
		my $j = JSON->new->canonical; $x->{$tb} = [ sort { $j->encode($a) cmp $j->encode($b) } map { my $r=$_; +{ map { ($_ => (defined $r->{$_} ? "$r->{$_}" : undef)) } keys %$r } } @{$x->{$tb}} ]; } return $x; };
	is_deeply($norm->($t), $norm->($orig), 'restaurar: db.sql lo devuelve todo, con su id, sus enlaces y el recuento de su padre (menos la cache)');
	eval { FakeV::run_sql($t, $sql); };
	like($@, qr/ERROR 1644 .*el id de la vista 2 ya lo tiene otra/, 'restaurar dos veces: para');
}

#--- a view and its parent, deleted together ------------------------------------------------
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, [ ab('Sede Hija A'), ab($OLD), ab('Sedes') ]);
	is(errs($p), '', 'una vista, su padre y una subvista, juntos: sin errores');
	is(join(' | ', map { "$_->{id}:".join(',',@{$_->{parents}}).':'.join(',',@{$_->{children}}) } @{$p->{actions}}), '3:: | 2::4 | 1::5', '... sus enlaces entre ellas no cuentan');
	like(join(' ',@{$p->{warnings}}), qr/"\Q$OLD\E": sus subvistas se quedan sin este padre, como en la consola: "Sede Hija B" .*"Sedes": .*: "Sede Madrid"$/, '... los avisos, solo de las que se quedan');
	is(join(' | ', map { /como en la consola: (.*)$/ ? $1 : '?' } @{$p->{warnings}}), '"Sede Hija B" | "Sede Madrid"', '... y no de las que se borran con ellas');
	my $bd = tempdir(CLEANUP=>1);
	my ($sum,$be) = CNMControl::Core::backup_deletes($c,$p,"$bd/backup",$LIM, sub { return (50e9, 84e9); });
	is($be // '', '', 'copia: sin errores');
	my $sql = slurp("$bd/backup/db.sql");
	is(scalar(() = $sql =~ /^INSERT INTO cfg_views2views /mg), 4, '... cada enlace, una vez (1>2, 1>5, 2>3, 2>4)');
	unlike($sql, qr/id_cfg_view IN \([\d,]*\b[123]\b/, '... y no comprueba que existan las que se borran con ella');
	$c->{backup_dir} = "$bd/backup";
	my $e = apply_plan($c,$p);
	is_deeply($e, [], 'aplica, en cualquier orden');
	is(join(',', map { $_->{id_cfg_view} } @{$t->{cfg_views}}).'|'.scalar(@{$t->{cfg_views2views}}), '4,5,6|0', '... las tres, fuera, y sus enlaces');
	FakeV::run_sql($t, $sql);
	delete $orig->{search_store2cfg_views2metrics}; delete $t->{search_store2cfg_views2metrics};
	my $norm = sub { my $x = Storable::dclone(shift); foreach my $tb (keys %$x) { next if (ref($x->{$tb}) ne 'ARRAY');
		my $j = JSON->new->canonical; $x->{$tb} = [ sort { $j->encode($a) cmp $j->encode($b) } map { my $r=$_; +{ map { ($_ => (defined $r->{$_} ? "$r->{$_}" : undef)) } keys %$r } } @{$x->{$tb}} ]; } return $x; };
	is_deeply($norm->($t), $norm->($orig), 'restaurar: las tres, con sus enlaces una vez');
}

#--- preconditions -------------------------------------------------------------------------
{
	my $t = base(); my ($p,$c) = xplan($t, [ ab($OLD) ]);
	push @{$t->{cfg_views2views}}, l2(2,5);
	my $b0 = Storable::dclone($t);
	my $e = apply_plan($c,$p);
	like(join(' ',@$e), qr/sus subvistas o su padre han cambiado desde el plan/, 'precondicion: una subvista nueva entre plan y apply');
	is_deeply($t, $b0, '... y no borra nada');
	$t = base(); ($p,$c) = xplan($t, [ ab($OLD) ]);
	$_->{name} = 'Otra' foreach (grep { $_->{id_cfg_view} == 2 } @{$t->{cfg_views}});
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/la vista 2 se llama "Otra"; ha cambiado desde el plan/, 'precondicion: renombrada entre plan y apply');
	$t = base(); ($p,$c) = xplan($t, [ ab($OLD) ]);
	$t->{fail_do} = 'DELETE FROM cfg_views2items'; $b0 = Storable::dclone($t);
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/borrar la vista \(deshecho\)/, 'un fallo a medias: se deshace');
	is_deeply($t, $b0, '... la base, como estaba');
}

#--- audit ------------------------------------------------------------------------------
{
	require CNMControl::Audit;
	my $t = base(); my ($p) = xplan($t, [ ab($OLD) ]);
	my $rows = CNMControl::Audit::audit_delete_rows(plan=>$p, ok=>1, run=>'/x/runs/20261214-1-apply', backup=>{ dir=>'/x/b' }, origin=>'-f', user=>'root', t0=>1, t1=>2);
	is($rows->[0]{descr}, "cnm-control borra view \"$OLD\"", 'auditoria: la vista');
}

done_testing();
