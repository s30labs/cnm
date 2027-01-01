#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the catalogs (20261209-cnmcontrol-0068; PROY-CNM-cnm-control-Ampliacion, stage 3,
# S17 to S24 of 31-dic-2026): the kinds device-type, view-type and ticket-type
# (CNMControl::Kind::Catalog), and the devices and views of the same plan that name them.
#
#   cd /opt/cnm/control && perl t/CTL_catalog.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Storable;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(kinds validate_state make_plan apply_plan check_deletes backup_deletes);
use CNMControl::Kind::Catalog;
use CNMControl::Kind::Device;
use CNMControl::Kind::View;

#--- A database of the catalogs: the names without case, as utf8_spanish_ci --------------
package FakeC;
my %TB = (cfg_host_types=>[qw(id_host_type descr)], cfg_views_types=>[qw(id_view_type name)], note_types=>[qw(id_note_type name)]);
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub quote { my ($s,$v)=@_; $v =~ s/'/''/g; return "'$v'"; }
sub _r { my ($t,$tb)=@_; return $t->{$tb} ||= []; }
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q =~ /^SELECT (\w+),(\w+) FROM (\w+)$/ && $TB{$3}) { my ($i,$n,$tb)=($1,$2,$3); return [ map { [ $_->{$i}, $_->{$n} ] } @{_r($t,$tb)} ]; }
	if ($q eq 'SELECT id_host_type,aname FROM devices_types2app WHERE type=1') { return [ map { [ $_->{id_host_type}, $_->{aname} ] } grep { $_->{type} == 1 } @{_r($t,'devices_types2app')} ]; }
	if ($q eq 'SELECT aname FROM cfg_monitor_apps') { return [ map { [ $_->{aname} ] } @{_r($t,'cfg_monitor_apps')} ]; }
	if ($q =~ /^SELECT aname FROM devices_types2app WHERE id_host_type=\? AND type=1( FOR UPDATE)?$/) {
		return [ map { [ $_->{aname} ] } grep { $_->{id_host_type} == $b[0] && $_->{type} == 1 } @{_r($t,'devices_types2app')} ]; }
	if ($q =~ /^SELECT \* FROM (\w+) WHERE (\w+)=\?$/) { my ($tb,$c)=($1,$2); return [ map { +{ %$_ } } grep { "$_->{$c}" eq "$b[0]" } @{_r($t,$tb)} ]; }
	die "query not simulated: $q";
}
sub selectrow_array {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	return ($t->{last_id}) if ($q eq 'SELECT LAST_INSERT_ID()');
	if ($q eq 'SELECT COUNT(*) FROM devices WHERE type=?')   { return scalar grep { lc $_->{type} eq lc $b[0] } @{_r($t,'devices')}; }
	if ($q eq 'SELECT COUNT(*) FROM cfg_views WHERE type=?') { return scalar grep { lc $_->{type} eq lc $b[0] } @{_r($t,'cfg_views')}; }
	if ($q =~ /^SELECT COUNT\(\*\) FROM (alerts|alerts_store|alerts_remote) WHERE id_note_type=\?$/) { return scalar grep { $_->{id_note_type} == $b[0] } @{_r($t,$1)}; }
	die "query not simulated: $q";
}
sub selectrow_hashref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q =~ /^SELECT (\w+) AS id,(\w+) AS name FROM (\w+) WHERE \2=\? FOR UPDATE$/) { my ($i,$n,$tb)=($1,$2,$3);
		my ($r) = grep { lc $_->{$n} eq lc $b[0] } @{_r($t,$tb)}; return $r ? { id=>$r->{$i}, name=>$r->{$n} } : undef; }
	die "query not simulated: $q";
}
sub do {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	die "simulated failure: $q\n" if ($t->{fail_do} && index($q,$t->{fail_do}) >= 0);
	if ($q =~ /^INSERT INTO (\w+) \((\w+)\) VALUES \(\?\)$/ && $TB{$1}) { my ($tb,$n)=($1,$2); my $id = ++$t->{seq}{$tb}; $t->{last_id}=$id; push @{_r($t,$tb)}, { $TB{$tb}[0]=>$id, $n=>$b[0] }; }
	elsif ($q =~ /^UPDATE (\w+) SET (\w+)=\? WHERE (\w+)=\?$/ && $TB{$1}) { my ($tb,$n,$i)=($1,$2,$3); $_->{$n}=$b[0] foreach (grep { $_->{$i} == $b[1] } @{_r($t,$tb)}); }
	elsif ($q =~ /^UPDATE (devices|cfg_views) SET type=\? WHERE type=\?$/) { my $tb=$1; $_->{type}=$b[0] foreach (grep { lc $_->{type} eq lc $b[1] } @{_r($t,$tb)}); }
	elsif ($q =~ /^DELETE FROM (\w+) WHERE (\w+)=\?$/) { my ($tb,$i)=($1,$2); $t->{$tb} = [ grep { $_->{$i} != $b[0] } @{_r($t,$tb)} ]; }
	elsif ($q eq 'DELETE FROM devices_types2app WHERE id_host_type=? AND type=1') { $t->{devices_types2app} = [ grep { ! ($_->{id_host_type} == $b[0] && $_->{type} == 1) } @{_r($t,'devices_types2app')} ]; }
	elsif ($q eq 'INSERT INTO devices_types2app (id_host_type,aname,type) VALUES (?,?,1)') { push @{_r($t,'devices_types2app')}, { id_host_type=>$b[0], aname=>$b[1], type=>1 }; }
	else { die "do not simulated: $q"; }
	return 1;
}
sub begin_work { $_[0]{saved}=Storable::dclone($_[0]{t}); }
sub commit     { }
sub rollback   { %{$_[0]{t}} = %{$_[0]{saved}}; }
# db.sql: its checks and its INSERT, as mysql would run them
sub run_sql {
my ($t0,$sql)=@_;
	my $t = Storable::dclone($t0);
	my $v = qr/(?:NULL|'(?:[^']|'')*')/;
	foreach my $l (split(/\n/, $sql)) {
		next if ($l =~ /^(--|SET NAMES|START TRANSACTION|COMMIT|DELIMITER|BEGIN NOT ATOMIC|END\/\/)/ || $l eq '');
		if ($l =~ /^  IF \(SELECT COUNT\(\*\) FROM (\w+) WHERE (\w+)=(\d+|'(?:[^']|'')*')\) <> (\d+) THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '(.*)'; END IF;$/) {
			my ($tb,$c,$x,$w,$m)=($1,$2,$3,$4,$5); $x =~ s/^'|'$//g; $x =~ s/''/'/g;
			die "ERROR 1644 (45000): $m\n" if ((scalar grep { lc "$_->{$c}" eq lc $x } @{_r($t,$tb)}) != $w); next;
		}
		if ($l =~ /^INSERT INTO (\w+) \((.*?)\) VALUES \((.*)\);$/) {
			my ($tb,$c,$vs)=($1,$2,$3);
			my @c = map { s/`//gr } split(/,/,$c);
			my @x = map { $_ eq 'NULL' ? undef : (s/^'|'$//gr =~ s/''/'/gr) } ($vs =~ /($v)(?:,|$)/g);
			my %r; @r{@c}=@x; push @{$t->{$tb}}, \%r; next;
		}
		die "sql not simulated: $l";
	}
	%$t0 = %$t;
}

#--- Test --------------------------------------------------------------------------
package main;
sub slurp { my $p=shift; open(my $fh,'<:raw',$p) or return undef; local $/; return <$fh>; }
sub base {
	return {
		cfg_host_types  => [ { id_host_type=>1, descr=>'Linux' }, { id_host_type=>2, descr=>'Windows' }, { id_host_type=>3, descr=>'Sin uso' } ],
		devices_types2app => [ { id_host_type=>1, aname=>'app_linux_reboot', type=>1 }, { id_host_type=>3, aname=>'app_ping', type=>1 }, { id_host_type=>3, aname=>'app_otra', type=>0 } ],
		cfg_monitor_apps => [ map { { aname=>$_ } } qw(app_linux_reboot app_ping app_traceroute) ],
		devices         => [ { id_dev=>1, type=>'Linux' }, { id_dev=>2, type=>'linux' }, { id_dev=>3, type=>'Windows' } ],
		cfg_views_types => [ { id_view_type=>1, name=>'Sedes' }, { id_view_type=>2, name=>'Libre' } ],
		cfg_views       => [ { id_cfg_view=>1, type=>'Sedes' } ],
		note_types      => [ { id_note_type=>1, name=>'Averia' }, { id_note_type=>2, name=>'Consulta' } ],
		alerts          => [ { id_alert=>1, id_note_type=>1 } ], alerts_store=>[], alerts_remote=>[ { id=>1, id_note_type=>1 } ],
		seq => { cfg_host_types=>3, cfg_views_types=>2, note_types=>2 },
	};
}
sub ctx { my ($t,%x)=@_; return { dbh=>FakeC->new($t), cid=>'default', cache=>{}, pending=>{}, %x }; }
sub st { my ($bk,$err) = validate_state({ version=>1, resources=>[@_] }); return ($bk,$err); }
sub xplan { my ($t,@res)=@_; my ($bk,$err) = st(@res); die "invalid: @$err" if (@$err); my $c=ctx($t); return (make_plan($c,$bk),$c); }
sub errs { my $p=shift; return join("\n", @{$p->{errors}}, @{$p->{derived}||[]}); }
sub acts { my $p=shift; return join("\n", map { "$_->{kind} $_->{op}: $_->{text}" } @{$p->{actions}}); }
sub dt { return { kind=>'device-type', @_ }; }
sub vt { return { kind=>'view-type', @_ }; }
sub tt { return { kind=>'ticket-type', @_ }; }
sub nm { my ($t,$tb,$i,$c)=@_; return join(',', map { "$_->{$i}=$_->{$c}" } sort { $a->{$i} <=> $b->{$i} } @{$t->{$tb}}); }
sub apps { my ($t)=@_; return join(',', map { "$_->{id_host_type}:$_->{aname}:$_->{type}" } sort { $a->{id_host_type} <=> $b->{id_host_type} || $a->{aname} cmp $b->{aname} } @{$t->{devices_types2app}}); }

#--- order --------------------------------------------------------------------------
is_deeply([kinds()], ['setting','device-type','view-type','ticket-type','field','view','device','metric-def','monitor','metric','alert-response'],
	'orden: setting, los catalogos (antes que las vistas y los equipos que los nombran), view, device...');

#--- validate ----------------------------------------------------------------------
{
	my $v = sub { my ($k,$r)=@_; my ($n,$e) = $k->validate($r); return $e // ''; };
	my $D='CNMControl::Kind::DeviceType'; my $V='CNMControl::Kind::ViewType'; my $T='CNMControl::Kind::TicketType';
	is($v->($D, dt(name=>'Servidores Linux', apps=>['app_ping'])), '', 'device-type con apps: valido');
	like($v->($V, vt(name=>'Sedes', apps=>[])), qr/clave desconocida 'apps' \(view-type: from, name, state\)/, 'view-type con apps: error');
	like($v->($T, tt(name=>'X', color=>1)), qr/clave desconocida 'color'/, 'clave desconocida: error');
	like($v->($D, dt()), qr/"name" tiene que ser un texto/, 'sin nombre: error');
	like($v->($D, dt(name=>' Linux')), qr/espacios al principio o al final/, 'espacios alrededor: error');
	like($v->($D, dt(name=>"O'Neill")), qr/no admite comillas/, 'una comilla: error (la consola la usa en sus consultas)');
	like($v->($D, dt(name=>"a<b")), qr/no admite comillas, .*< ni >/, '< : error');
	like($v->($D, dt(name=>"a\tb")), qr/caracteres de control/, 'un tabulador: error');
	is($v->($V, vt(name=>'x' x 100)), '', 'view-type de 100 caracteres: valido');
	like($v->($V, vt(name=>'x' x 101)), qr/de mas de 100 caracteres/, '... de 101: error (cfg_views.type es varchar(100))');
	is($v->($D, dt(name=>'x' x 255)), '', 'device-type de 255: valido');
	like($v->($D, dt(name=>'x' x 256)), qr/de mas de 255/, '... de 256: error');
	like($v->($D, dt(name=>'X', state=>'absent', apps=>[])), qr/"state": "absent" va solo/, 'absent con apps: error');
	like($v->($D, dt(name=>'X', state=>'absent', from=>'Y')), qr/va solo/, 'absent con from: error');
	like($v->($D, dt(name=>'X', state=>'borrar')), qr/state: "absent" o "present"/, 'state desconocido: error');
	like($v->($D, dt(name=>'X', from=>'X')), qr/es el mismo que "name"/, 'from igual a name: error');
	is($v->($D, dt(name=>'LINUX', from=>'Linux')), '', 'from que solo cambia las mayusculas: valido');
	like($v->($D, dt(name=>'X', apps=>'app_ping')), qr/"apps" tiene que ser una lista/, 'apps no lista: error');
	like($v->($D, dt(name=>'X', apps=>['app ping'])), qr/no es un aname/, 'apps con un espacio: error');
	like($v->($D, dt(name=>'X', apps=>['app_ping','APP_PING'])), qr/'APP_PING' esta repetida/, 'apps repetida: error');
	my ($bk,$e) = validate_state({ version=>1, resources=>[ { %{dt(name=>'X', state=>'absent')}, _from_profile=>1 } ] });
	like(join(' ',@$e), qr/borrar \("state": "absent"\) solo desde un fichero con -f/, 'borrar desde un perfil: error');
	($bk,$e) = st(dt(name=>'X'), dt(name=>'x', apps=>['app_ping']));
	like(join(' ',@$e), qr/device-type 'x' repetido con valores distintos/, 'el mismo tipo dos veces, distinto: error');
}

#--- plan ------------------------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, dt(name=>'linux'), vt(name=>'SEDES'), tt(name=>'Averia'));
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||3', 'los que ya existen (sin mayusculas): sin cambios');
	($p) = xplan($t, dt(name=>'Routers', apps=>['APP_PING','app_traceroute']));
	is(acts($p), 'device-type add: tipo de equipo "Routers" con las aplicaciones app_ping, app_traceroute', 'crear, con sus apps (con el aname como esta)');
	($p) = xplan($t, dt(name=>'Routers', apps=>['app_ping','app_noexiste']));
	like(errs($p), qr/apps: no existe la aplicacion app_noexiste \(cfg_monitor_apps\)/, 'una app que no existe: error');
	($p) = xplan($t, dt(name=>'Linux', apps=>['app_linux_reboot']));
	is(scalar(@{$p->{actions}}), 0, 'las mismas apps: sin cambios');
	($p) = xplan($t, dt(name=>'Linux', apps=>['app_ping']));
	is(acts($p), 'device-type update: tipo de equipo "Linux": aplicaciones app_linux_reboot -> app_ping', 'otras apps: update');
	($p) = xplan($t, dt(name=>'Linux', apps=>[]));
	is(acts($p), 'device-type update: tipo de equipo "Linux": aplicaciones app_linux_reboot -> (ninguna)', 'apps vacia: se las quita');
	($p) = xplan($t, dt(name=>'Linux'));
	is(scalar(@{$p->{actions}}), 0, 'sin "apps": no se tocan');
	($p) = xplan($t, dt(name=>'Servidores Linux', from=>'linux'));
	is(acts($p), 'device-type rename: tipo de equipo "Linux" -> "Servidores Linux" (y en sus 2 equipos)', 'renombrar: con sus equipos');
	($p) = xplan($t, dt(name=>'LINUX', from=>'Linux'));
	is(acts($p), 'device-type rename: tipo de equipo "Linux" -> "LINUX" (y en sus 2 equipos)', 'renombrar solo las mayusculas');
	($p) = xplan($t, dt(name=>'Windows', from=>'Linux'));
	like(errs($p), qr/existen los dos, 'Windows' y 'Linux' \("from"\): no se puede renombrar/, 'renombrar a uno que existe: error');
	($p) = xplan($t, dt(name=>'Windows', from=>'NoExiste'));
	is(scalar(@{$p->{actions}}).'|'.errs($p), '0|', 'ya renombrado (existe name, no from): sin cambios');
	($p) = xplan($t, dt(name=>'Nuevo', from=>'NoExiste'));
	like(errs($p), qr/"from" 'NoExiste' no existe/, 'from que no existe y name tampoco: error');
	($p) = xplan($t, tt(name=>'Incidencia', from=>'Averia'));
	is(acts($p), 'ticket-type rename: tipo de ticket "Averia" -> "Incidencia"', 'ticket-type: renombrar, solo el nombre (las alertas guardan el id)');
	($p) = xplan($t, vt(name=>'Oficinas', from=>'Sedes'));
	is(acts($p), 'view-type rename: tipo de vista "Sedes" -> "Oficinas" (y en sus 1 vistas)', 'view-type: renombrar, con sus vistas');
	($p) = xplan($t, dt(name=>'Linux', state=>'absent'));
	like(errs($p), qr/device-type Linux\): no se borra: lo usan 2 equipos \(cambialos antes; la consola les dejaria el tipo vacio\)/, 'borrar uno en uso: error, con cuantos');
	($p) = xplan($t, tt(name=>'Averia', state=>'absent'));
	like(errs($p), qr/no se borra: lo usan 1 alertas, 1 alertas remotas/, 'ticket-type en uso por alertas: error');
	($p) = xplan($t, vt(name=>'Sedes', state=>'absent'));
	like(errs($p), qr/no se borra: lo usan 1 vistas/, 'view-type en uso: error');
	($p) = xplan($t, dt(name=>'sin uso', state=>'absent'));
	is(acts($p).'|'.errs($p), 'device-type delete: tipo de equipo "Sin uso" (cfg_host_types id_host_type=3), con sus 1 aplicaciones|', 'borrar uno sin uso');
	is_deeply(CNMControl::Core::delete_counts($p), { 'device-type'=>1 }, '... cuenta 1 para el tope');
	my $lim = JSON->new->decode(slurp("$FindBin::Bin/../rules/limits.json"));
	is(join(',', map { $lim->{max_delete}{$_} } qw(device-type view-type ticket-type)), '2,2,2', 'limits.json: tope de 2 por catalogo');
	is(join(' ',@{check_deletes($p,$lim,undef)}), '', '... 1 cabe');
	like(join(' ',@{check_deletes($p,{ max_delete=>{} },undef)}), qr/borra 1 device-type y el tope \(max_delete.device-type/, '... sin tope: error');
	($p) = xplan($t, dt(name=>'NoExiste', state=>'absent'));
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'borrar uno que no existe: sin cambios');
	($p) = xplan($t, dt(name=>'Servidores', from=>'Linux'), dt(name=>'Linux'));
	like(errs($p), qr/'Linux' sale en otro device-type de este estado: renombrarlo o borrarlo y usarlo, en dos pasos/, 'renombrar y volver a usar el nombre viejo: error');
	($p) = xplan($t, dt(name=>'Sin uso', state=>'absent'), dt(name=>'Otro', from=>'Sin uso'));
	like(errs($p), qr/'Sin uso' sale en otro device-type/, 'borrar y renombrar el mismo: error');
}

#--- devices and views of the same plan ----------------------------------------------
{
	my $dev = sub { my ($type,$cat,$d)=@_;
		my ($bk) = st({ kind=>'device', name=>'srv-01', domain=>'local', ip=>'10.0.0.5', type=>$type });
		my $c = { cache=>{ types=>{ Linux=>1, Windows=>1 }, fields=>{} }, pending=>{}, dev_touch=>{}, catalog=>{ 'device-type'=>$cat } };
		my ($a,$e) = CNMControl::Kind::Device->diff($bk->{device}[0], { by_ip=>($d ? [$d] : []), by_name=>($d ? [$d] : []) }, $c);
		return join('|', (map { "$_->{op}" } @$a), @$e); };
	my $none = { new=>{}, gone=>{}, renamed=>{} };
	is($dev->('Linux', $none), 'create', 'equipo nuevo con un tipo que existe');
	like($dev->('Routers', $none), qr/el tipo 'Routers' no existe \(cnm-control list types; o un device-type en el estado\)/, '... uno que no existe: error');
	is($dev->('Routers', { %$none, new=>{ routers=>'Routers' } }), 'create', '... uno creado en el plan');
	like($dev->('routers', { %$none, new=>{ routers=>'Routers' } }), qr/no existe/, '... con otras mayusculas: error (devices.type se escribe tal cual)');
	like($dev->('Linux', { new=>{ 'servidores'=>'Servidores' }, gone=>{ linux=>1 }, renamed=>{ linux=>'Servidores' } }), qr/el tipo 'Linux' se borra o se renombra en este mismo estado/, '... uno renombrado en el plan: error');
	my $d = { id_dev=>7, name=>'srv-01', domain=>'local', ip=>'10.0.0.5', type=>'Linux', critic=>50, geodata=>'', status=>0, version=>2, community=>'x' };
	is($dev->('Servidores', { new=>{ 'servidores'=>'Servidores' }, gone=>{ linux=>1 }, renamed=>{ linux=>'Servidores' } }, $d), '',
		'equipo con el tipo que se renombra, con el nombre nuevo: sin cambio propio (lo cambia el rename)');
	like($dev->('Windows', { new=>{ 'servidores'=>'Servidores' }, gone=>{ linux=>1 }, renamed=>{ linux=>'Servidores' } }, $d), qr/^update/, '... con otro tipo: su cambio');

	my $view = sub { my ($type,$cat,$v)=@_;
		my ($bk) = st({ kind=>'view', name=>'Madrid', ($v ? () : (create=>JSON::true)), fields=>{ type=>$type } });
		my $c = { cid=>'default', cache=>{}, pending=>{}, catalog=>{ 'view-type'=>$cat } };
		my ($a,$e) = CNMControl::Kind::View->diff($bk->{view}[0], { view=>$v, views=>{}, types=>{ sedes=>'Sedes' }, cid_ip=>{ ip=>'10.0.0.1' } }, $c);
		return join('|', (map { "$_->{op}:".($_->{fields} ? $_->{fields}{type} : join(',',sort keys %{$_->{changes}||{}})) } @$a), @$e); };
	is($view->('sedes', $none), 'create:Sedes', 'vista nueva con un tipo que existe (como esta)');
	is($view->('oficinas', { %$none, new=>{ oficinas=>'Oficinas' } }), 'create:Oficinas', '... uno creado en el plan');
	like($view->('Sedes', { new=>{ oficinas=>'Oficinas' }, gone=>{ sedes=>1 }, renamed=>{ sedes=>'Oficinas' } }), qr/el tipo de vista 'Sedes' se borra o se renombra en este mismo estado/, '... uno renombrado: error');
	like($view->('Otro', $none), qr/el tipo de vista 'Otro' no existe/, '... uno que no existe: error');
	my $v = { id=>1, name=>'Madrid', type=>'Sedes', itil_type=>1, global=>0, cid=>'default', cid_ip=>'10.0.0.1' };
	is($view->('Oficinas', { new=>{ oficinas=>'Oficinas' }, gone=>{ sedes=>1 }, renamed=>{ sedes=>'Oficinas' } }, $v), '', 'vista con el tipo que se renombra: sin cambio propio');
}

#--- apply -----------------------------------------------------------------------------
{
	my $t = base();
	my ($p,$c) = xplan($t, dt(name=>'Routers', apps=>['app_ping']), dt(name=>'Servidores Linux', from=>'Linux', apps=>['app_ping','app_linux_reboot']),
								 dt(name=>'Windows', apps=>['app_traceroute']), vt(name=>'Oficinas', from=>'Sedes'), vt(name=>'Tiendas'), tt(name=>'Incidencia', from=>'Averia'));
	is(errs($p), '', 'plan con altas, renombrados y apps: sin errores');
	is_deeply(apply_plan($c,$p), [], 'aplica');
	is(nm($t,'cfg_host_types','id_host_type','descr'), '1=Servidores Linux,2=Windows,3=Sin uso,4=Routers', '... los tipos de equipo, con su id');
	is(join(',', map { $_->{type} } @{$t->{devices}}), 'Servidores Linux,Servidores Linux,Windows', '... sus equipos, renombrados (los dos, sin mayusculas)');
	is(apps($t), '1:app_linux_reboot:1,1:app_ping:1,2:app_traceroute:1,3:app_otra:0,3:app_ping:1,4:app_ping:1', '... sus apps (type=1; la de type=0, igual)');
	is(nm($t,'cfg_views_types','id_view_type','name').'|'.$t->{cfg_views}[0]{type}, '1=Oficinas,2=Libre,3=Tiendas|Oficinas', '... los tipos de vista y sus vistas');
	is(nm($t,'note_types','id_note_type','name').'|'.$t->{alerts}[0]{id_note_type}, '1=Incidencia,2=Consulta|1', '... el de ticket, y sus alertas con el mismo id');
	my ($p2) = xplan($t, dt(name=>'Routers', apps=>['app_ping']), dt(name=>'Servidores Linux', from=>'Linux', apps=>['app_ping','app_linux_reboot']), vt(name=>'Oficinas', from=>'Sedes'), tt(name=>'Incidencia', from=>'Averia'));
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', 'el plan repetido: sin cambios');

	# Changed between the plan and the apply: that action, not applied; the earlier ones, yes
	$t = base();
	($p,$c) = xplan($t, dt(name=>'Routers'), dt(name=>'Servidores', from=>'Linux'), tt(name=>'Nuevo'));
	push @{$t->{cfg_host_types}}, { id_host_type=>9, descr=>'servidores' };
	my $e = apply_plan($c,$p);
	like(join(' ',@$e), qr/^device-type: "Servidores" ya existe; ha cambiado desde el plan \(no se ha cambiado; las anteriores del plan, si\)/, 'cambiado desde el plan: error');
	is(nm($t,'cfg_host_types','id_host_type','descr').'|'.join(',', map { $_->{type} } @{$t->{devices}}), '1=Linux,2=Windows,3=Sin uso,4=Routers,9=servidores|Linux,linux,Windows', '... sin renombrar ni el tipo ni sus equipos; el anterior, creado');
	is(nm($t,'note_types','id_note_type','name'), '1=Averia,2=Consulta', '... y los kinds siguientes, sin aplicar');
	$t = base();
	($p,$c) = xplan($t, dt(name=>'Linux', apps=>['app_ping']));
	push @{$t->{devices_types2app}}, { id_host_type=>1, aname=>'app_traceroute', type=>1 };
	like(join(' ',@{apply_plan($c,$p)}), qr/"Linux": sus aplicaciones han cambiado desde el plan/, 'apps cambiadas desde el plan: error');
	$t = base();
	($p,$c) = xplan($t, dt(name=>'Sin uso', state=>'absent'));
	push @{$t->{devices}}, { id_dev=>9, type=>'Sin uso' };
	like(join(' ',@{apply_plan($c,$p)}), qr/"Sin uso": ahora lo usan 1 equipos; ha cambiado desde el plan/, 'borrar uno que ahora se usa: error');
	is(scalar(@{$t->{cfg_host_types}}), 3, '... no se borra');
	$t = base(); $t->{fail_do} = 'UPDATE devices SET type';
	($p,$c) = xplan($t, dt(name=>'Servidores', from=>'Linux'));
	like(join(' ',@{apply_plan($c,$p)}), qr/simulated failure/, 'falla el UPDATE de sus equipos: error');
	is(nm($t,'cfg_host_types','id_host_type','descr'), '1=Linux,2=Windows,3=Sin uso', '... y el tipo, sin renombrar (una transaccion)');
}

#--- copy, delete, restore -------------------------------------------------------------------
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, dt(name=>'Sin uso', state=>'absent'), tt(name=>'Consulta', state=>'absent'));
	my $bd = tempdir(CLEANUP=>1);
	my ($sum,$be) = backup_deletes($c,$p,"$bd/backup",{ max_delete=>{}, backup=>{ max_mb=>2048, min_free_pct=>20 } }, sub { return (50e9, 84e9); });
	is($be // '', '', 'copia: sin errores');
	my $sql = slurp("$bd/backup/db.sql");
	like($sql, qr/^INSERT INTO cfg_host_types \(`descr`,`id_host_type`\) VALUES \('Sin uso','3'\);$/m, 'db.sql: el tipo, con su id');
	is(scalar(() = $sql =~ /^INSERT INTO devices_types2app /mg), 2, '... sus dos filas de apps (type 1 y 0)');
	like($sql, qr/FROM cfg_host_types WHERE id_host_type=3\) <> 0 .*el id 3 de cfg_host_types ya lo tiene otro/, '... comprueba el id libre');
	like($sql, qr/FROM note_types WHERE name='Consulta'\) <> 0 .*ya hay otro tipo de ticket con su nombre/, '... y el nombre libre');
	my $st = JSON->new->canonical->decode(slurp("$bd/backup/state.json"));
	is(JSON->new->canonical->encode($st->{resources}), '[{"apps":["app_ping"],"kind":"device-type","name":"Sin uso"},{"kind":"ticket-type","name":"Consulta"}]', 'state.json: los dos, con sus apps');
	my ($ns,$ne) = validate_state({ version=>1, resources=>$st->{resources} });
	is(join(' ',@$ne), '', '... y es un estado valido');
	$c->{backup_dir} = "$bd/backup";
	is_deeply(apply_plan($c,$p), [], 'aplica');
	is(nm($t,'cfg_host_types','id_host_type','descr').'|'.apps($t), '1=Linux,2=Windows|1:app_linux_reboot:1', '... el tipo, fuera, con todas sus apps (tambien la de type=0)');
	is(nm($t,'note_types','id_note_type','name'), '1=Averia', '... el de ticket, fuera');
	FakeC::run_sql($t, $sql);
	my $norm = sub { my $x = Storable::dclone(shift); delete $x->{seq}; delete $x->{last_id}; foreach my $tb (keys %$x) { next if (ref($x->{$tb}) ne 'ARRAY');
		my $j = JSON->new->canonical; $x->{$tb} = [ sort { $j->encode($a) cmp $j->encode($b) } map { my $r=$_; +{ map { ($_ => (defined $r->{$_} ? "$r->{$_}" : undef)) } keys %$r } } @{$x->{$tb}} ]; } return $x; };
	is_deeply($norm->($t), $norm->($orig), 'restaurar: db.sql lo devuelve todo, con sus ids');
	eval { FakeC::run_sql($t, $sql); };
	like($@, qr/ERROR 1644 .*el id 3 de cfg_host_types ya lo tiene otro/, 'restaurar dos veces: para');
}

#--- export --------------------------------------------------------------------------
{
	my $t = base();
	my $res = [ map { @{ $_->export_all(ctx($t)) } } qw(CNMControl::Kind::DeviceType CNMControl::Kind::ViewType CNMControl::Kind::TicketType) ];
	is(JSON->new->canonical->encode($res), '[{"apps":["app_linux_reboot"],"kind":"device-type","name":"Linux"},{"apps":["app_ping"],"kind":"device-type","name":"Sin uso"},{"apps":[],"kind":"device-type","name":"Windows"},'.
		'{"kind":"view-type","name":"Libre"},{"kind":"view-type","name":"Sedes"},{"kind":"ticket-type","name":"Averia"},{"kind":"ticket-type","name":"Consulta"}]', 'export: los tres catalogos, con las apps');
	my ($bk,$e) = validate_state({ version=>1, resources=>$res });
	is(join(' ',@$e), '', '... un estado valido');
	my ($p) = xplan($t, @$res);
	is(scalar(@{$p->{actions}}).'|'.errs($p), '0|', '... y su plan, sin cambios');
}

done_testing();
