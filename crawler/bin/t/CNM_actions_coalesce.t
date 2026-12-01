#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba de Crawler::Actions::Coalesce (REG-CNM-Deuda 4.145, S2; PROY-CNM-Provision-
# Concurrente 3.2). Solo la decision de que se agrupa: no toca la base de datos.
# Cada regla tiene un caso que se pone en rojo si la regla se quita.
#
#   perl t/CNM_actions_coalesce.t            (desde /opt/crawler/bin, o con -I)
#------------------------------------------------------------------------------
use lib "/opt/crawler/bin";
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use Crawler::Actions::Coalesce qw(coalesce_key coalesce_plan);

sub R { my ($id,$params,%o)=@_; return { 'id_qactions'=>$id, 'task'=>'setmetric', 'action'=>'setmetric', 'cmd'=>'', 'format'=>0, 'id_proxy'=>1, 'params'=>$params, %o }; }
sub plan_of { return [ map { [ $_->{'keep'}, @{$_->{'merged'}} ] } @{coalesce_plan(\@_)} ]; }

# --- Que se agrupa (J2: solo setmetric en modo 0) ------------------------------------
ok(defined coalesce_key(R(1,'id_dev=7;fast=1;cid=default')), 'la provision de la consola se agrupa');
ok(defined coalesce_key(R(1,'id_dev=7;fast=1;cid=default;init=0')), 'init=0 tambien es modo 0');
ok(defined coalesce_key(R(1,'id_dev=1,2,3;fast=1;cid=default')), 'un grupo de equipos');
ok(defined coalesce_key(R(1,'id_dev=7')), 'solo id_dev');
foreach my $init (1,2,3,4,5,10,11) {
	ok(! defined coalesce_key(R(1,"id_dev=7;fast=1;cid=default;init=$init")), "init=$init no se agrupa");
}
ok(! defined coalesce_key(R(1,'id_dev=7;init=1;cid=default;default=1.300.snmp.x')), 'con lista de metricas no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7;fast=1;cid=default;otra=1')), 'una clave de mas no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7;fast=1;fast=0')), 'una clave repetida no se agrupa');
ok(! defined coalesce_key(R(1,'fast=1;cid=default')), 'sin id_dev no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7 or 1=1;fast=1')), 'id_dev que no es una lista de enteros no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=;fast=1')), 'id_dev vacio no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7,x;fast=1')), 'id_dev con algo que no es un entero no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7,,8;fast=1')), 'id_dev con una coma de mas no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7;fast=1;cid=a=b')), 'un valor con = no se agrupa');
ok(! defined coalesce_key(R(1,'')), 'sin parametros no se agrupa');
ok(! defined coalesce_key(R(1,undef)), 'parametros nulos no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7;fast=1',task=>'delmetricdata')), 'otra tarea no se agrupa');
ok(! defined coalesce_key(R(1,'id_dev=7;fast=1',task=>undef)), 'sin tarea no se agrupa');

# --- La clave (J1: parametros identicos) ----------------------------------------------
is(coalesce_key(R(1,'id_dev=7;fast=1;cid=default')), coalesce_key(R(2,'cid=default;id_dev=7;fast=1')), 'el orden de las claves no importa');
is(coalesce_key(R(1,'id_dev=7;fast=1;')), coalesce_key(R(2,'id_dev=7;fast=1')), 'un ; final no importa');
isnt(coalesce_key(R(1,'id_dev=7;fast=1')), coalesce_key(R(2,'id_dev=8;fast=1')), 'otro equipo, otra clave');
isnt(coalesce_key(R(1,'id_dev=1,2,3;fast=1')), coalesce_key(R(2,'id_dev=2,3,4;fast=1')), 'grupos que se solapan no coinciden');
is(coalesce_key(R(1,'id_dev=1,2;fast=1')), coalesce_key(R(2,'id_dev=2,1;fast=1')), 'id_dev 1,2 y 2,1 son la misma orden');
is(coalesce_key(R(1,'id_dev=1,2;fast=1')), coalesce_key(R(2,'id_dev=2,1,2;fast=1')), 'un equipo repetido no cuenta');
is(coalesce_key(R(1,'id_dev=7;fast=1')), coalesce_key(R(2,'id_dev=07;fast=1')), '07 y 7 son el mismo equipo');
isnt(coalesce_key(R(1,'id_dev=1,2;fast=1')), coalesce_key(R(2,'id_dev=1,2,3;fast=1')), 'otro conjunto, otra clave');
isnt(coalesce_key(R(1,'id_dev=7;fast=1')), coalesce_key(R(2,'id_dev=7;fast=0')), 'otro fast, otra clave');
isnt(coalesce_key(R(1,'id_dev=7;fast=1')), coalesce_key(R(2,'id_dev=7')), 'con y sin fast, otra clave');
isnt(coalesce_key(R(1,'id_dev=7;cid=default')), coalesce_key(R(2,'id_dev=7;cid=otro')), 'otro cid, otra clave');
isnt(coalesce_key(R(1,'id_dev=7')), coalesce_key(R(2,'id_dev=7;init=0')), 'sin init y con init=0 no se mezclan');
isnt(coalesce_key(R(1,'id_dev=7')), coalesce_key(R(2,'id_dev=7',id_proxy=>2)), 'otro id_proxy, otra clave');
isnt(coalesce_key(R(1,'id_dev=7')), coalesce_key(R(2,'id_dev=7',format=>1)), 'otro format, otra clave');
isnt(coalesce_key(R(1,'id_dev=7')), coalesce_key(R(2,'id_dev=7',cmd=>'x')), 'otro cmd, otra clave');
isnt(coalesce_key(R(1,'id_dev=7')), coalesce_key(R(2,'id_dev=7',action=>'otra')), 'otra action, otra clave');

# --- El plan (J3: se queda la mas antigua) ---------------------------------------------
my $C='id_dev=7;fast=1;cid=default';
is_deeply(plan_of(R(10,$C)), [], 'una sola: no hay nada que agrupar');
is_deeply(plan_of(R(10,$C),R(11,$C),R(12,$C)), [[10,11,12]], 'tres iguales: se ejecuta la 10');
is_deeply(plan_of(R(12,$C),R(10,$C),R(11,$C)), [[10,11,12]], 'aunque lleguen desordenadas, la mas antigua');
is_deeply(plan_of(R(10,$C),R(11,'id_dev=8;fast=1;cid=default'),R(12,$C),R(13,'id_dev=8;fast=1;cid=default')),
	[[10,12],[11,13]], 'dos equipos, dos grupos');
is_deeply(plan_of(R(10,$C),R(11,"$C;init=1"),R(12,$C)), [[10,12]], 'la de otro modo queda fuera y se ejecuta aparte');
is_deeply(plan_of(R(10,'id_dev=3,1;fast=1'),R(11,'id_dev=1,3;fast=1')), [[10,11]], 'mismo conjunto en otro orden: se agrupa');
is_deeply(plan_of(R(10,"$C;init=3"),R(11,"$C;init=3")), [], 'dos reinicios iguales no se agrupan');
is_deeply(plan_of(R('x',$C),R(11,$C),R(12,$C)), [[11,12]], 'id no numerico: fuera');
is_deeply(plan_of(), [], 'cola vacia');

done_testing();
