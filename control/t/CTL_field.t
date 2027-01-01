#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the user fields (20261209-cnmcontrol-0069; PROY-CNM-cnm-control-Ampliacion §4.4, S17 to
# S24): the kind field (CNMControl::Kind::Field), the devices that use them (list fields and fields
# of the same plan), and their export.
#
#   cd /opt/cnm/control && perl t/CTL_field.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use utf8;
use Test::More;
use Storable;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(kinds validate_state make_plan apply_plan check_deletes backup_deletes);
use CNMControl::Kind::Field;
use CNMControl::Kind::Device;

#--- A database of the fields: devices_custom_types, and the columns of devices_custom_data ----
# t: { types => [ {id,descr,tipo} ], cols => { columnaN => 'varchar(255)'|'text' }, data => { id_dev => { columnaN => v } } }
package FakeF;
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub quote { my ($s,$v)=@_; $v =~ s/'/''/g; return "'$v'"; }
sub _val { my ($t,$id,$c)=@_; return exists $t->{data}{$id}{$c} ? $t->{data}{$id}{$c} : '-'; }
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q eq "SHOW COLUMNS FROM devices_custom_data LIKE 'columna%'") { return [ map { [ $_, $t->{cols}{$_} ] } sort keys %{$t->{cols}} ]; }
	if ($q eq "SHOW COLUMNS FROM devices_custom_data LIKE ?") { return [ map { [ $_, $t->{cols}{$_} ] } grep { $_ eq $b[0] } keys %{$t->{cols}} ]; }
	if ($q eq 'SELECT id,descr,tipo FROM devices_custom_types') { return [ map { [ $_->{id}, $_->{descr}, $_->{tipo} ] } @{$t->{types}} ]; }
	if ($q eq 'SELECT id FROM devices_custom_types WHERE tipo=3') { return [ map { [ $_->{id} ] } grep { ($_->{tipo} // 0) == 3 } @{$t->{types}} ]; }
	if ($q eq 'SELECT * FROM devices_custom_types WHERE id=?') { return [ map { +{ %$_ } } grep { $_->{id} == $b[0] } @{$t->{types}} ]; }
	if ($q =~ /^SELECT id_dev,(columna\d+) FROM devices_custom_data WHERE \1<>'-' AND \1<>'' ORDER BY id_dev$/) { my $c=$1;
		return [ map { [ $_, $t->{data}{$_}{$c} ] } grep { exists $t->{data}{$_}{$c} && $t->{data}{$_}{$c} ne '-' && $t->{data}{$_}{$c} ne '' } sort { $a <=> $b } keys %{$t->{data}} ]; }
	die "query not simulated: $q";
}
sub selectrow_array {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	return ($t->{last_id}) if ($q eq 'SELECT LAST_INSERT_ID()');
	if ($q =~ /^SELECT COUNT\(\*\) FROM devices_custom_data WHERE (columna\d+)<>'-' AND \1<>''$/) { my $c=$1; die "Unknown column '$c'\n" if (! $t->{cols}{$c});
		return scalar grep { exists $t->{data}{$_}{$c} && $t->{data}{$_}{$c} ne '-' && $t->{data}{$_}{$c} ne '' } keys %{$t->{data}}; }
	if ($q eq 'SELECT COUNT(*) FROM devices_custom_types WHERE descr=? FOR UPDATE') { return scalar grep { lc $_->{descr} eq lc $b[0] } @{$t->{types}}; }
	if ($q eq 'SELECT id FROM devices_custom_types WHERE descr=?') { my ($r) = grep { lc $_->{descr} eq lc $b[0] } @{$t->{types}}; return $r ? ($r->{id}) : (); }
	die "query not simulated: $q";
}
sub selectrow_hashref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q eq 'SELECT id,descr,tipo FROM devices_custom_types WHERE id=? FOR UPDATE' || $q eq 'SELECT * FROM devices_custom_types WHERE id=? FOR UPDATE') {
		my ($r) = grep { $_->{id} == $b[0] } @{$t->{types}}; return $r ? { %$r } : undef; }
	die "query not simulated: $q";
}
sub do {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	die "simulated failure: $q\n" if ($t->{fail_do} && index($q,$t->{fail_do}) >= 0);
	if ($q =~ /^ALTER TABLE devices_custom_data /) { delete $s->{saved}; }		# implicit commit
	if ($q eq 'INSERT INTO devices_custom_types (descr,tipo) VALUES (?,?)') { my $id = ++$t->{seq}; $t->{last_id}=$id; push @{$t->{types}}, { id=>$id, descr=>$b[0], tipo=>$b[1] }; }
	elsif ($q =~ /^INSERT INTO devices_custom_types \((.*)\) VALUES/) { my @c = split(/,/,$1); my %r; @r{@c}=@b; push @{$t->{types}}, \%r; }
	elsif ($q eq 'UPDATE devices_custom_types SET descr=?,tipo=? WHERE id=?') { foreach (grep { $_->{id} == $b[2] } @{$t->{types}}) { $_->{descr}=$b[0]; $_->{tipo}=$b[1]; } }
	elsif ($q eq 'DELETE FROM devices_custom_types WHERE id=?') { $t->{types} = [ grep { $_->{id} != $b[0] } @{$t->{types}} ]; }
	elsif ($q eq 'DELETE FROM devices_custom_types WHERE id=? AND descr=?') { $t->{types} = [ grep { ! ($_->{id} == $b[0] && $_->{descr} eq $b[1]) } @{$t->{types}} ]; }
	elsif ($q =~ /^ALTER TABLE devices_custom_data ADD COLUMN (columna\d+) (varchar\(255\)|text) character set utf8 collate utf8_spanish_ci NOT NULL default '-'$/) {
		die "Duplicate column name '$1'\n" if ($t->{cols}{$1}); $t->{cols}{$1}=$2; }
	elsif ($q =~ /^ALTER TABLE devices_custom_data DROP COLUMN (columna\d+)$/) { my $c=$1; die "Can't DROP '$c'\n" if (! $t->{cols}{$c}); delete $t->{cols}{$c}; delete $_->{$c} foreach (values %{$t->{data}}); }
	else { die "do not simulated: $q"; }
	return 1;
}
sub begin_work { $_[0]{saved}=Storable::dclone($_[0]{t}); }
sub commit     { delete $_[0]{saved}; }
sub rollback   { %{$_[0]{t}} = %{$_[0]{saved}} if ($_[0]{saved}); delete $_[0]{saved}; }
# db.sql as mysql runs it: its checks, its ALTER, its INSERT and its UPDATE
sub run_sql {
my ($t,$sql)=@_;
	my $v = qr/(?:NULL|'(?:[^']|'')*')/;
	foreach my $l (split(/\n/, $sql)) {
		next if ($l =~ /^(--|SET NAMES|START TRANSACTION|COMMIT|DELIMITER|BEGIN NOT ATOMIC|END\/\/)/ || $l eq '');
		if ($l =~ /^  IF \((.*)\) <> (\d+) THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '(.*)'; END IF;$/) {
			my ($q,$w,$m)=($1,$2,$3); my $n;
			if    ($q =~ /^SELECT COUNT\(\*\) FROM devices_custom_types WHERE id=(\d+)$/) { my $i=$1; $n = grep { $_->{id} == $i } @{$t->{types}}; }
			elsif ($q =~ /^SELECT COUNT\(\*\) FROM devices_custom_types WHERE descr='((?:[^']|'')*)'$/) { my $x=$1; $x =~ s/''/'/g; $n = grep { lc $_->{descr} eq lc $x } @{$t->{types}}; }
			elsif ($q =~ /^SELECT COUNT\(\*\) FROM information_schema\.COLUMNS WHERE TABLE_SCHEMA=DATABASE\(\) AND TABLE_NAME='devices_custom_data' AND COLUMN_NAME='(columna\d+)'$/) { $n = $t->{cols}{$1} ? 1 : 0; }
			else { die "guard not simulated: $q"; }
			die "ERROR 1644 (45000): $m\n" if ($n != $w); next;
		}
		if ($l =~ /^(ALTER TABLE .*);$/) { FakeF->new($t)->do($1); next; }
		if ($l =~ /^INSERT INTO devices_custom_types \((.*?)\) VALUES \((.*)\);$/) {
			my @c = map { s/`//gr } split(/,/,$1); my @x = map { $_ eq 'NULL' ? undef : (s/^'|'$//gr =~ s/''/'/gr) } ($2 =~ /($v)(?:,|$)/g);
			my %r; @r{@c}=@x; push @{$t->{types}}, \%r; next;
		}
		if ($l =~ /^UPDATE devices_custom_data SET (columna\d+)=('(?:[^']|'')*') WHERE id_dev=(\d+);$/) { my ($c,$x,$i)=($1,$2,$3); $x =~ s/^'|'$//g; $x =~ s/''/'/g; $t->{data}{$i}{$c}=$x; next; }
		die "sql not simulated: $l";
	}
}

#--- Test --------------------------------------------------------------------------
package main;
sub slurp { my $p=shift; open(my $fh,'<:raw',$p) or return undef; local $/; return <$fh>; }
sub base {
	return {
		types => [ { id=>1, descr=>'Sede', tipo=>0 }, { id=>2, descr=>'Notas', tipo=>1 }, { id=>3, descr=>'Contactos', tipo=>3 }, { id=>5, descr=>'Huerfano', tipo=>0 } ],
		cols  => { columna1=>'varchar(255)', columna2=>'varchar(255)', columna3=>'text' },
		data  => { 10=>{ columna1=>'Madrid', columna2=>'-', columna3=>'["ana","luis"]' }, 11=>{ columna1=>'-', columna2=>'x', columna3=>'-' }, 12=>{ columna1=>'Bilbao', columna2=>'-', columna3=>'-' } },
		seq   => 5,
	};
}
sub ctx { my ($t,%x)=@_; return { dbh=>FakeF->new($t), cid=>'default', cache=>{}, pending=>{}, %x }; }
sub st { my ($bk,$err) = validate_state({ version=>1, resources=>[@_] }); return ($bk,$err); }
sub xplan { my ($t,@res)=@_; my ($bk,$err) = st(@res); die "invalid: @$err" if (@$err); my $c=ctx($t); return (make_plan($c,$bk),$c); }
sub errs { my $p=shift; return join("\n", @{$p->{errors}}, @{$p->{derived}||[]}); }
sub warns { my $p=shift; return join("\n", @{$p->{warnings}||[]}); }
sub acts { my $p=shift; return join("\n", map { "$_->{kind} $_->{op}: $_->{text}" } @{$p->{actions}}); }
sub fd { return { kind=>'field', @_ }; }
sub types { my $t=shift; return join(',', map { "$_->{id}=$_->{descr}:".($_->{tipo}//'') } sort { $a->{id} <=> $b->{id} } @{$t->{types}}); }
sub cols { my $t=shift; return join(',', map { "$_=$t->{cols}{$_}" } sort keys %{$t->{cols}}); }

#--- order ------------------------------------------------------------------------------
is_deeply([kinds()], ['setting','device-type','view-type','ticket-type','field','view','device','metric-def','monitor','metric','alert-response'],
	'orden: field, despues de los catalogos y antes que las vistas y los equipos');

#--- the values of a list, as json_encode of PHP -------------------------------------------
is(CNMControl::Kind::Field::list_encode(['Málaga','a/b','x y']), '["M\u00e1laga","a\/b","x y"]', 'una lista, como json_encode de PHP (\uXXXX y \/)');
is(CNMControl::Kind::Field::list_encode([]), '[]', 'la lista vacia: []');
is(CNMControl::Kind::Field::list_encode(['😀']), '["\ud83d\ude00"]', 'fuera del plano basico: los dos \u, como PHP');
is_deeply(CNMControl::Kind::Field::list_decode('["M\u00e1laga","a\/b"]'), ['Málaga','a/b'], 'y se lee de vuelta');
is_deeply(CNMControl::Kind::Field::list_decode('-'), [], "'-' (sin valor): vacia");
is(CNMControl::Kind::Field::list_decode('Madrid'), undef, 'un texto que no es una lista: undef');
is(CNMControl::Kind::Field::list_decode('[["a"]]'), undef, 'una lista de listas: undef');

#--- validate ----------------------------------------------------------------------------
{
	my $F='CNMControl::Kind::Field';
	my $v = sub { my ($n,$e) = $F->validate(shift); return $e // ''; };
	is($v->(fd(name=>'Sede', type=>'short')), '', 'short: valido');
	is($v->(fd(name=>'Sede', type=>'list')), '', 'list: valido');
	like($v->(fd(name=>'Sede', type=>'numero')), qr/type: short, long, url o list/, 'otro type: error');
	like($v->(fd(name=>'Sede', tipo=>0)), qr/clave desconocida 'tipo' \(field: from, name, state, type\)/, 'clave desconocida: error');
	like($v->(fd(name=>"Se'de")), qr/no admite comillas/, 'una comilla: error');
	like($v->(fd(name=>'a&|&b')), qr/no admite '&\|&'/, 'el separador del CSV: error');
	like($v->(fd(name=>'x' x 256)), qr/de mas de 255/, '256 caracteres: error');
	like($v->(fd(name=>'Sede', state=>'absent', type=>'short')), qr/va solo/, 'absent con type: error');
	like($v->(fd(name=>'Sede', from=>'Sede')), qr/es el mismo que "name"/, 'from igual a name: error');
	my ($bk,$e) = st(fd(name=>'Sede', state=>'absent'), { kind=>'device-type', name=>'X' });
	like(join(' ',@$e), qr/un estado que borra un campo de usuario \("state": "absent"\) solo lleva borrados de campos: los otros 1 recursos, en otro apply/, 'borrar un campo con otro recurso: error');
	($bk,$e) = st(fd(name=>'Sede', state=>'absent'), fd(name=>'Notas', state=>'absent'));
	is(join(' ',@$e), '', '... dos borrados de campos: valido');
}

#--- plan --------------------------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, fd(name=>'sede', type=>'short'), fd(name=>'Contactos', type=>'list'), fd(name=>'Notas'));
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||3', 'los que ya estan (y sin "type"): sin cambios');
	($p) = xplan($t, fd(name=>'Proveedor', type=>'url'), fd(name=>'Roles', type=>'list'));
	is(acts($p), "field add: campo de usuario \"Proveedor\" (url, columna varchar(255))\nfield add: campo de usuario \"Roles\" (list, columna text)", 'crear: su columna, varchar o text');
	($p) = xplan($t, fd(name=>'Proveedor'));
	like(errs($p), qr/es nuevo: falta "type"/, 'crear sin type: error');
	($p) = xplan($t, fd(name=>'Sede', type=>'long'));
	is(acts($p), 'field update: campo de usuario "Sede"; tipo short -> long', 'short a long: solo el tipo');
	($p) = xplan($t, fd(name=>'Sede', type=>'list'));
	like(errs($p), qr/de short a list no se cambia \(la columna y los valores de todos los equipos cambiarian; S20\)/, 'a list: error');
	($p) = xplan($t, fd(name=>'Contactos', type=>'url'));
	like(errs($p), qr/de list a url no se cambia/, 'desde list: error');
	($p) = xplan($t, fd(name=>'Sede principal', from=>'sede'));
	is(acts($p), 'field rename: campo de usuario "Sede" -> "Sede principal" (columna1: la columna y sus valores se quedan)', 'renombrar: solo el nombre');
	($p) = xplan($t, fd(name=>'Sede principal', from=>'Sede', type=>'url'));
	is(acts($p), 'field rename: campo de usuario "Sede" -> "Sede principal" (columna1: la columna y sus valores se quedan); tipo short -> url', 'renombrar y cambiar el tipo');
	($p) = xplan($t, fd(name=>'Notas', from=>'Sede'));
	like(errs($p), qr/existen los dos/, 'renombrar a uno que existe: error');
	($p) = xplan($t, fd(name=>'Sede', from=>'NoExiste'));
	is(scalar(@{$p->{actions}}).'|'.errs($p), '0|', 'ya renombrado: sin cambios');
	($p) = xplan($t, fd(name=>'Huerfano', type=>'long'));
	like(errs($p), qr/el campo "Huerfano" no tiene su columna columna5 \(la consola lo quita al guardar un campo\): solo se puede borrar/, 'un campo sin columna: error');
	($p) = xplan($t, fd(name=>'Huerfano', state=>'absent'));
	is(acts($p).'|'.warns($p), 'field delete: campo de usuario "Huerfano" (columna5, sin columna, con valor en 0 equipos)|field Huerfano: el campo "Huerfano" no tiene su columna columna5: solo se borra la fila', '... pero se puede borrar');
	($p) = xplan($t, fd(name=>'Sede', state=>'absent'));
	is(acts($p), 'field delete: campo de usuario "Sede" (columna1, varchar(255), con valor en 2 equipos)', 'borrar: con cuantos equipos tienen valor');
	is(warns($p), 'field Sede: el campo "Sede" tiene valor en 2 equipos: se borran (la copia de la ejecucion los guarda)', '... y el aviso');
	my $lim = JSON->new->decode(slurp("$FindBin::Bin/../rules/limits.json"));
	is($lim->{max_delete}{field}, 1, 'limits.json: tope de 1 campo');
	is(join(' ',@{check_deletes($p,$lim,undef)}), '', '... 1 cabe');
	($p) = xplan($t, fd(name=>'Sede', state=>'absent'), fd(name=>'Notas', state=>'absent'));
	like(join(' ',@{check_deletes($p,$lim,undef)}), qr/borra 2 field y el tope \(max_delete.field/, '... 2 no');
	($p) = xplan($t, fd(name=>'Nuevo', from=>'Sede'), fd(name=>'Sede', type=>'short'));
	like(errs($p), qr/'Sede' sale en otro field de este estado/, 'renombrar y volver a usar el nombre: error');
	$t->{cols}{columna2} = 'text';
	($p) = xplan($t, fd(name=>'Notas', type=>'long'));
	like(warns($p), qr/el campo "Notas" es long y su columna columna2 es text/, 'una columna que no es la de su tipo: aviso');
}

#--- apply -------------------------------------------------------------------------------
{
	my $t = base();
	my ($p,$c) = xplan($t, fd(name=>'Proveedor', type=>'url'), fd(name=>'Roles', type=>'list'), fd(name=>'Sede principal', from=>'Sede', type=>'long'));
	is_deeply(apply_plan($c,$p), [], 'aplica: dos altas y un renombrado');
	is(types($t), '1=Sede principal:1,2=Notas:1,3=Contactos:3,5=Huerfano:0,6=Proveedor:2,7=Roles:3', '... las filas, con su id y su tipo');
	is(cols($t), 'columna1=varchar(255),columna2=varchar(255),columna3=text,columna6=varchar(255),columna7=text', '... sus columnas');
	is($t->{data}{10}{columna1}, 'Madrid', '... el renombrado conserva sus valores');
	my @alter = grep { /^ALTER/ } @{$c->{dbh}{log}};
	is($alter[0], "ALTER TABLE devices_custom_data ADD COLUMN columna6 varchar(255) character set utf8 collate utf8_spanish_ci NOT NULL default '-'", '... el ALTER, como create_devices_custom_data');
	is($alter[1], "ALTER TABLE devices_custom_data ADD COLUMN columna7 text character set utf8 collate utf8_spanish_ci NOT NULL default '-'", '... y como create_devices_custom_datatext');
	my ($p2) = xplan($t, fd(name=>'Proveedor', type=>'url'), fd(name=>'Roles', type=>'list'), fd(name=>'Sede principal', from=>'Sede', type=>'long'));
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', 'otra vez: sin cambios');

	# S18: the ALTER fails, the row goes
	$t = base(); $t->{fail_do} = 'ADD COLUMN';
	($p,$c) = xplan($t, fd(name=>'Proveedor', type=>'url'));
	like(join(' ',@{apply_plan($c,$p)}), qr/"Proveedor": falla el ALTER TABLE de columna6 .*se ha borrado su fila: no queda nada/, 'falla el ALTER: error');
	is(types($t).'|'.cols($t), '1=Sede:0,2=Notas:1,3=Contactos:3,5=Huerfano:0|columna1=varchar(255),columna2=varchar(255),columna3=text', '... y no queda ni la fila ni la columna');
	# A column without a field with the id of the new one
	$t = base(); $t->{cols}{columna6} = 'varchar(255)';
	($p,$c) = xplan($t, fd(name=>'Proveedor', type=>'url'));
	like(join(' ',@{apply_plan($c,$p)}), qr/ya hay una columna columna6 sin campo/, 'una columna sin campo con su id: error');
	is(types($t), '1=Sede:0,2=Notas:1,3=Contactos:3,5=Huerfano:0', '... sin la fila');
	# Changed since the plan
	$t = base();
	($p,$c) = xplan($t, fd(name=>'Sede', type=>'url'));
	$t->{types}[0]{tipo} = 1;
	like(join(' ',@{apply_plan($c,$p)}), qr/"Sede" ya no existe o ha cambiado desde el plan/, 'el tipo cambiado desde el plan: error');
	is($t->{types}[0]{tipo}, 1, '... no se toca');
	$t = base();
	($p,$c) = xplan($t, fd(name=>'Sede', state=>'absent'));
	$t->{data}{11}{columna1} = 'Sevilla';
	like(join(' ',@{apply_plan($c,$p)}), qr/"Sede": ahora tiene valor en 3 equipos y el plan decia 2; ha cambiado desde el plan/, 'borrar con valores nuevos desde el plan: error');
	is(types($t).'|'.cols($t), '1=Sede:0,2=Notas:1,3=Contactos:3,5=Huerfano:0|columna1=varchar(255),columna2=varchar(255),columna3=text', '... no se borra nada');
	# The DROP fails: the row goes back
	$t = base(); $t->{fail_do} = 'DROP COLUMN';
	($p,$c) = xplan($t, fd(name=>'Sede', state=>'absent'));
	like(join(' ',@{apply_plan($c,$p)}), qr/falla el ALTER TABLE DROP COLUMN columna1 .*su fila ha vuelto: queda como estaba/, 'falla el DROP: error');
	is(types($t).'|'.$t->{data}{10}{columna1}, '1=Sede:0,2=Notas:1,3=Contactos:3,5=Huerfano:0|Madrid', '... la fila vuelve y los valores estan');
}

#--- copy, delete, restore -------------------------------------------------------------------
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, fd(name=>'Contactos', state=>'absent'));
	my $bd = tempdir(CLEANUP=>1);
	my ($sum,$be) = backup_deletes($c,$p,"$bd/backup",{ max_delete=>{}, backup=>{ max_mb=>2048, min_free_pct=>20 } }, sub { return (50e9, 84e9); });
	is($be // '', '', 'copia: sin errores');
	my $sql = slurp("$bd/backup/db.sql");
	like($sql, qr/^ALTER TABLE devices_custom_data ADD COLUMN columna3 text character set utf8 collate utf8_spanish_ci NOT NULL default '-';\nSTART TRANSACTION;\nINSERT INTO devices_custom_types /m, 'db.sql: la columna (text), y despues la fila en su transaccion');
	like($sql, qr/^UPDATE devices_custom_data SET columna3='\["ana","luis"\]' WHERE id_dev=10;$/m, '... y el valor del equipo que lo tiene');
	is(scalar(() = $sql =~ /^UPDATE /mg), 1, '... solo ese');
	like($sql, qr/COLUMN_NAME='columna3'\) <> 0 .*ya hay una columna columna3/, '... comprueba antes que la columna no esta');
	my $st = JSON->new->canonical->decode(slurp("$bd/backup/state.json"));
	is(JSON->new->canonical->encode($st->{resources}), '[{"kind":"field","name":"Contactos","type":"list"}]', 'state.json: el campo, con su tipo');
	like(slurp("$bd/backup/LEEME.txt"), qr/Su ALTER TABLE no va en la transaccion/, 'LEEME: lo dice');
	$c->{backup_dir} = "$bd/backup";
	is_deeply(apply_plan($c,$p), [], 'aplica');
	is(types($t).'|'.cols($t), '1=Sede:0,2=Notas:1,5=Huerfano:0|columna1=varchar(255),columna2=varchar(255)', '... sin la fila ni la columna');
	FakeF::run_sql($t, $sql);
	my $norm = sub { my $x = Storable::dclone(shift); delete $x->{seq}; delete $x->{last_id}; $x->{types} = [ sort { $a->{id} <=> $b->{id} } @{$x->{types}} ];
		foreach my $r (@{$x->{types}}) { $r->{$_} = "$r->{$_}" foreach (keys %$r); }
		foreach my $d (values %{$x->{data}}) { foreach (keys %$d) { delete $d->{$_} if ($d->{$_} eq '-'); } } return $x; };
	is_deeply($norm->($t), $norm->($orig), 'restaurar: db.sql lo devuelve todo (columna, fila con su id y valores)');
	eval { FakeF::run_sql($t, $sql); };
	like($@, qr/ERROR 1644 .*el id 3 de devices_custom_types ya lo tiene otro/, 'restaurar dos veces: para antes del ALTER');
}

#--- devices that use the fields --------------------------------------------------------
{
	my $dv = sub { my ($fields,$cat,$custom,$cache)=@_;
		my ($bk,$e) = st({ kind=>'device', name=>'srv-01', domain=>'local', ip=>'10.0.0.5', fields=>$fields });
		return join(' ',@$e) if (@$e);
		my $c = { cache=>($cache || { types=>{}, fields=>{ SEDE=>'Sede', CONTACTOS=>'Contactos' }, field_cols=>{ SEDE=>'columna1', CONTACTOS=>'columna3' }, field_tipo=>{ SEDE=>0, CONTACTOS=>3 } }),
					 pending=>{}, dev_touch=>{}, catalog=>{ field=>($cat || {}) } };
		my $d = $custom ? { id_dev=>10, name=>'srv-01', domain=>'local', ip=>'10.0.0.5', type=>'', critic=>50, geodata=>'', status=>0, version=>0, community=>'', custom=>$custom } : undef;
		my ($a,$er) = CNMControl::Kind::Device->diff($bk->{device}[0], { by_ip=>($d ? [$d] : []), by_name=>($d ? [$d] : []) }, $c);
		return join(' | ', @$er) if (@$er);
		return join(' | ', map { $_->{op}.' '.JSON->new->canonical->encode($_->{fchanges} || {}) } @$a) if (@$a);
		return 'sin cambios';
	};
	my $cur = { columna1=>'Madrid', columna3=>'["ana","luis"]' };
	is($dv->({ Contactos=>['ana','luis'] }, undef, $cur), 'sin cambios', 'lista igual: sin cambios');
	is($dv->({ Contactos=>'ana|luis' }, undef, $cur), 'sin cambios', "... dada como texto con '|' (inventario): sin cambios");
	is($dv->({ Contactos=>['ana','Íñigo'] }, undef, $cur), 'update {"columna3":["[\"ana\",\"luis\"]","[\"ana\",\"\\\\u00cd\\\\u00f1igo\"]","Contactos"]}', 'otra lista: se escribe como PHP');
	is($dv->({ Contactos=>[] }, undef, { columna1=>'Madrid', columna3=>'-' }), 'sin cambios', "lista vacia y '-': sin cambios");
	is($dv->({ Contactos=>['ana'] }, undef, { columna1=>'Madrid', columna3=>'["ana"]' }), 'sin cambios', 'la misma lista');
	is($dv->({ Contactos=>['a/b'] }, undef, { columna1=>'Madrid', columna3=>'["a/b"]' }), 'sin cambios', '... aunque la consola la escriba de otra forma (/ sin escapar)');
	like($dv->({ Sede=>['Madrid'] }, undef, $cur), qr/el campo de usuario 'Sede' no es de lista: su valor es un texto/, 'una lista en un campo que no es de lista: error');
	like($dv->({ Contactos=>['ana',''] }), qr/un valor de la lista no es un texto, o esta vacio/, 'un valor vacio en la lista: error');
	like($dv->({ Contactos=>['a|b'] }), qr/tiene '\|'/, "un valor con '|': error");
	like($dv->({ Contactos=>['a"b'] }), qr/caracteres no admitidos/, 'un valor con comillas: error');
	is($dv->({ Contactos=>['ana'] }), 'create {}', 'equipo nuevo con una lista: create');
	my $new = { new=>{ roles=>{ name=>'Roles', tipo=>3, col=>undef } }, gone=>{}, renamed=>{} };
	is($dv->({ Roles=>['admin'] }, $new, $cur), 'update {"=Roles":["-","[\"admin\"]","Roles"]}', 'un campo que se crea en el plan: su columna, al aplicar');
	like($dv->({ Otro=>'x' }, $new, $cur), qr/el campo de usuario 'Otro' no existe \(cnm-control list fields; o un field en el estado\)/, 'uno que no existe: error');
	my $ren = { new=>{ 'sede principal'=>{ name=>'Sede principal', tipo=>0, col=>'columna1' } }, gone=>{ sede=>1 }, renamed=>{ sede=>'Sede principal' } };
	is($dv->({ 'Sede principal'=>'Madrid' }, $ren, $cur), 'sin cambios', 'renombrado en el plan, con el nombre nuevo: su columna de siempre');
	like($dv->({ Sede=>'Madrid' }, $ren, $cur), qr/el campo de usuario 'Sede' se borra o se renombra en este mismo estado/, '... con el viejo: error');
	is(CNMControl::Kind::Device::_field_col(FakeF->new(base()), 'contactos'), 'columna3', '_field_col: la columna por el nombre, al aplicar');
	is(CNMControl::Kind::Device::_field_col(FakeF->new(base()), 'NoExiste'), undef, '... y undef si no existe');
}

#--- export --------------------------------------------------------------------------------
{
	my $t = base(); $t->{types}[3]{tipo} = 7;
	my $res = CNMControl::Kind::Field->export_all(ctx($t));
	is(JSON->new->canonical->encode($res), '[{"kind":"field","name":"Contactos","type":"list"},{"kind":"field","name":"Huerfano"},{"kind":"field","name":"Notas","type":"long"},{"kind":"field","name":"Sede","type":"short"}]',
		'export: los campos con su tipo (sin type uno de un tipo desconocido)');
	my ($bk,$e) = validate_state({ version=>1, resources=>$res });
	is(join(' ',@$e), '', '... es un estado valido');
}

done_testing();
