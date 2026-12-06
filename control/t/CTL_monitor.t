#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the pure parts of the kind "monitor" (0049; PROY-CNM-cnm-control-Diseno §3.14):
# the closed grammar of the expressions (D5), how the console stores them (D1, D7) and the
# identifiers of a new monitor (D2). The flow (plan, apply, watch by cause) is in CTL_flow.t.
#
#   cd /opt/cnm/control && perl t/CTL_monitor.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Digest::MD5 qw(md5_hex);
use CNMControl::Core qw(kinds);
use CNMControl::Kind::Monitor;

my $M = 'CNMControl::Kind::Monitor';

#--- D5: the grammar ---------------------------------------------------------------
# The expressions measured in wwcnmprd03 (5-dic-2026) outside the basic characters, and others
foreach my $e ('(v1+v2)>16000 && v3=0', '(v1+v2)>15500 && (v1+v2)<=16000 && v3=0', '(v1<-1000) || (v1>1000)',
					'v1>10 && v1<=20', 'v2=0 && (v3+v4)>0', 'v1<100||v2<100||v3<100||v4<100', '(v1>5)&&(v2=0)',
					'v1>90', 'v1 <> 0', 'v1 != 2', 'V1>1 and v2<3 or v3==4', '(v1/v2)*100>10', 'v25>0.5', '-v1>-2') {
	my ($err) = CNMControl::Kind::Monitor::expr_error($e);
	is($err, '', "gramatica: acepta '$e'");
}
foreach my $x ([ 'v1>1 or system("id")', qr/'s' no esta admitido/ ], [ 'v1>1;v1<3', qr/';' no esta admitido/ ],
					[ 'v1>1:v1>2', qr/':' no esta admitido/ ], [ '`id`', qr/'`' no esta admitido/ ], [ '$x>1', qr/'\$' no esta admitido/ ],
					[ 'qx/id/', qr/'q' no esta admitido/ ], [ 'v1>1 and die', qr/'d' no esta admitido/ ], [ 'v26>1', qr/v26: solo v1 a v25/ ],
					[ 'v0>1', qr/v0: solo v1 a v25/ ], [ '(v1>1', qr/falta un parentesis de cierre/ ], [ 'v1>1)', qr/sobra '\)'/ ],
					[ 'v1>>1', qr/falta un valor antes de '>'/ ], [ 'v1 > 1 and', qr/termina sin completar/ ], [ 'v1 2', qr/sobra '2'/ ],
					[ '', qr/vacia/ ], [ 'v1>'.('1' x 120), qr/de mas de 120 caracteres/ ], [ 'v1>1 xor v2', qr/'x' no esta admitido/ ]) {
	my ($err) = CNMControl::Kind::Monitor::expr_error($x->[0]);
	like($err // '', $x->[1], "gramatica: rechaza '".substr($x->[0],0,30)."'");
}
is_deeply((CNMControl::Kind::Monitor::expr_error('v3>v1 and v12<2'))[1], [1,3,12], 'gramatica: las variables que usa');

#--- validate ----------------------------------------------------------------------
my ($n,$e) = $M->validate({ kind=>'monitor', subtype=>'xagt_004018', cause=>'  DNS lento  ', expr=>{ red=>'v1>3', orange=>' v1>1 ', yellow=>'' }, window=>300 });
is($e, undef, 'validate: valido');
is_deeply($n, { kind=>'monitor', subtype=>'xagt_004018', cause=>'DNS lento', expr=>{ 1=>'v1>3', 2=>'v1>1' }, window=>300 }, '... causa sin espacios en los extremos, condiciones por severidad, la vacia fuera');
foreach my $x ([ { subtype=>'x', cause=>'c', expr=>{ red=>'v1>1' }, foo=>1 }, qr/clave desconocida 'foo'/ ],
					[ { cause=>'c', expr=>{ red=>'v1>1' } }, qr/falta "subtype"/ ],
					[ { subtype=>'x', cause=>'  ', expr=>{ red=>'v1>1' } }, qr/falta "cause"/ ],
					[ { subtype=>'x', cause=>"a\tb", expr=>{ red=>'v1>1' } }, qr/caracteres de control/ ],
					[ { subtype=>'x', cause=>'c', expr=>'v1>1' }, qr/falta "expr"/ ],
					[ { subtype=>'x', cause=>'c', expr=>{ critical=>'v1>1' } }, qr/clave desconocida 'critical'/ ],
					[ { subtype=>'x', cause=>'c', expr=>{ red=>'' } }, qr/sin ninguna condicion/ ],
					[ { subtype=>'x', cause=>'c', expr=>{ red=>'v1>1;system(1)' } }, qr/expr\.red 'v1>1;system\(1\)': ';' no esta admitido/ ],
					[ { subtype=>'x', cause=>'c', expr=>{ red=>'v1>1' }, window=>-1 }, qr/window: segundos/ ],
					[ { subtype=>'x', cause=>'c', expr=>{ red=>'v1>1' }, monitor=>"s x" }, qr/monitor no valido/ ]) {
	my (undef,$er) = $M->validate({ kind=>'monitor', %{$x->[0]} });
	like($er // '', $x->[1], "validate: $x->[1]");
}
is($M->key({ subtype=>'XA', cause=>' Dns Lento ' }), 'xa|dns lento', 'clave: subtipo y causa sin mayusculas ni espacios en los extremos (D2)');

#--- D1, D7: as the console stores it ---------------------------------------------------
is_deeply([ CNMControl::Kind::Monitor::db_expr({ 2=>'v1>1' }) ], [ 'v1>1', 2 ], 'una condicion: esa, con su severidad');
is_deeply([ CNMControl::Kind::Monitor::db_expr({ 1=>'v1>3', 3=>'v1>1' }) ], [ 'v1>3::v1>1', 1 ], 'varias: las tres posiciones con ":" y la mas grave');
is_deeply([ CNMControl::Kind::Monitor::db_expr({ 1=>'v1>3', 2=>'v1>1' }) ], [ 'v1>3:v1>1:', 1 ], '... la tercera, vacia');
is_deeply(CNMControl::Kind::Monitor::parse_db('v1>3::v1>1', 1), { 1=>'v1>3', 3=>'v1>1' }, 'leer de la base: por posicion');
is_deeply(CNMControl::Kind::Monitor::parse_db('v1>3', 2), { 2=>'v1>3' }, '... una sola: con su severidad');
is_deeply(CNMControl::Kind::Monitor::parse_db('v1>20:v1>10 && v1<=20:v1>0 && v1<=10', 1), { 1=>'v1>20', 2=>'v1>10 && v1<=20', 3=>'v1>0 && v1<=10' }, '... la forma medida en wwcnmprd03');
is(CNMControl::Kind::Monitor::tip_text('DNS check', 'Tiempo|Errores', { 2=>'v1>1' }),
	'Monitor para la metrica "DNS check" que genera una alerta de severidad NARANJA cuando se cumple la siguiente expresión (v1&gt;1) que equivale a:<br><strong>Tiempo&gt;1</strong>',
	'documentacion: una condicion, como la consola');
is(CNMControl::Kind::Monitor::tip_text('DNS check', 'Tiempo||Errores', { 1=>'v2>3', 3=>'v1>1' }),
	"Monitor para la metrica \"DNS check\" que genera una alerta con las siguientes severidades:\n- ROJA cuando se cumple la expresión v2&gt;3 que equivale a <strong>Errores&gt;3</strong>\n- AMARILLA cuando se cumple la expresión v1&gt;1 que equivale a <strong>Tiempo&gt;1</strong>\n",
	'... varias, y los items vacios no cuentan');

#--- canon: the same conditions written in another form (identity C, 6-dic-2026) --------------
foreach my $x ([ 'v2=0 and v1<>2', ' V2 == 0 && v1 != 2 ' ], [ 'v1>3.0 or v2<1', 'v1>3||v2<1' ], [ 'v1>=3', 'v1 >= 3' ]) {
	is(CNMControl::Kind::Monitor::canon($x->[0]), CNMControl::Kind::Monitor::canon($x->[1]), "canon: '$x->[0]' = '$x->[1]'");
}
foreach my $x ([ 'v1>3', 'v1>=3' ], [ 'v1>3', 'v2>3' ], [ 'v1>3', 'v1>30' ], [ '(v1>3)', 'v1>3' ], [ 'v1=3', 'v1!=3' ]) {
	isnt(CNMControl::Kind::Monitor::canon($x->[0]), CNMControl::Kind::Monitor::canon($x->[1]), "canon: '$x->[0]' <> '$x->[1]'");
}
is(CNMControl::Kind::Monitor::canon('A; Fuera'), 'a;fuera', 'canon: un texto fuera de la gramatica, sin espacios ni mayusculas');

#--- D2: identifiers -------------------------------------------------------------------
my @c = CNMControl::Kind::Monitor::candidates('xagt_004018', ' DNS Lento ');
is($c[0], 's_xagt_004018-'.substr(md5_hex('dns lento'),0,8), 'identificador: md5 de la causa comparada');
is($c[1], 's_xagt_004018-'.substr(md5_hex("dns lento\0001"),0,8), '... si esta ocupado, md5 de la causa y 1');
is_deeply([ CNMControl::Kind::Monitor::candidates('xagt_004018','dns lento') ], \@c, '... siempre el mismo (un plan guardado lo compara)');

#--- Order: monitors before the metrics that use them (D6) ----------------------------------
my @k = kinds();
my %i = map { $k[$_]=>$_ } 0..$#k;
ok($i{monitor} < $i{metric}, 'orden: monitor antes que metric');

done_testing();
