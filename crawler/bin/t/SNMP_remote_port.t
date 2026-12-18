#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba del puerto SNMP por metrica (clave remote_port de cfg_monitor_snmp.params) en
# Crawler::SNMP y en la provision (ProvisionLite), y del fin de la MIB en
# core_snmp_table. Sin red ni base de datos: SNMP::Session y el store son simulados.
#
#   perl t/SNMP_remote_port.t      (desde /opt/crawler/bin)
#------------------------------------------------------------------------------
use lib "/opt/crawler/bin";
use FindBin; use lib "$FindBin::Bin/..";
BEGIN { $ENV{'MIBS'}='ALL'; }
use strict;
use Test::More;
use ProvisionLite;

my $P2222='[{"key":"remote_port","value":"2222"}]';
my @PORTS=();			# puertos con los que se ha abierto sesion
my $SESSION=undef;	# lo que devuelve SNMP::Session->new
{ no warnings 'redefine';
  *SNMP::Session::new = sub { my ($c,%a)=@_; push @PORTS,$a{'RemotePort'}; return $SESSION; };
  *Crawler::SNMP::log = sub { }; *ProvisionLite::log = sub { }; }

sub ports { my $f=shift; @PORTS=(); $f->(); return join(',',map { defined $_ ? $_ : 'undef' } @PORTS); }

my $s=Crawler::SNMP->new();
my %B=('host_ip'=>'192.0.2.1','community'=>'x','version'=>2,'name'=>'m');

#--- snmp_port
is($s->snmp_port({}),161,'sin params: 161');
is($s->snmp_port({params=>''}),161,'params vacio: 161');
is($s->snmp_port({params=>$P2222}),2222,'remote_port en params');
is($s->snmp_port({params=>'[{"key":"context","value":"c"},{"key":"remote_port","value":2222}]'}),2222,'remote_port con otra clave, numerico');
is($s->snmp_port({params=>$P2222,remote_port=>3333}),3333,'manda el puerto ya resuelto');
is($s->snmp_port({params=>'[{"key":"context","value":"c"}]'}),161,'otra clave: 161');
is($s->snmp_port({params=>'USO de remote_port'}),161,'params que no es JSON: 161');
is($s->snmp_port({params=>'"remote_port"'}),161,'JSON que no es una lista: 161');
foreach my $v ('','0','65536','22a','2222;id','-1','$(id)') {
	is($s->snmp_port({params=>'[{"key":"remote_port","value":"'.$v.'"}]'}),161,"valor no valido '$v': 161");
}

#--- funciones de lectura
foreach my $f (qw(core_snmp_get core_snmp_table core_snmp_table_hash core_snmp_get_columns)) {
	is(ports(sub { $s->$f({%B,oid=>'sysDescr'}) }),'161',"$f sin params: 161");
	is(ports(sub { $s->$f({%B,oid=>'sysDescr',params=>$P2222}) }),'2222',"$f con remote_port: 2222");
}

#--- snmp_get_iid: el puerto va en la orden, y con 161 la orden no cambia
{
	my @cmd=(); no warnings 'redefine';
	local *Crawler::SNMP::safe_snmpwalk = sub { push @cmd,$_[1]; return []; };
	$s->snmp_get_iid({%B,oid=>'ifDescr',oid_tab=>'ifMtu'});
	is(scalar(grep { / 192\.0\.2\.1 if(Mtu|Descr) $/ } @cmd),2,'snmp_get_iid sin puerto: la orden de siempre');
	@cmd=(); $s->snmp_get_iid({%B,oid=>'ifDescr',oid_tab=>'ifMtu',remote_port=>2222});
	is(scalar(grep { / 192\.0\.2\.1:2222 if(Mtu|Descr) $/ } @cmd),2,'snmp_get_iid con puerto: ip:2222 en las dos');
}

#--- claves range@puerto
is($s->range_key('IF-MIB::ifTable',161),'IF-MIB::ifTable','range_key: con 161 no cambia');
is(join('|',$s->range_split($s->range_key('IF-MIB::ifTable',2222))),'IF-MIB::ifTable|2222','range_key y range_split');
is(join('|',$s->range_split('.1.3.6.1.2.1.1.1.0')),'.1.3.6.1.2.1.1.1.0|161','range_split sin puerto');

#--- snmp_check_table_cols: cada clave en su puerto, y el hash del equipo queda como estaba
{
	my @c=(); no warnings 'redefine';
	local *Crawler::SNMP::core_snmp_get_columns = sub { push @c,'T '.$_[1]->{oid}.' '.$_[0]->snmp_port($_[1]); $_[0]->err_num(0); return {1=>{c=>1}}; };
	local *Crawler::SNMP::core_snmp_get = sub { push @c,'G '.$_[1]->{oid}.' '.$_[0]->snmp_port($_[1]); $_[0]->err_num(0); return [1]; };
	my %d=%B; my %v=('X::t'=>0,'X::t@2222'=>0,'.1.3.6.1.4.1.5.0'=>0,'.1.3.6.1.4.1.5.0@2222'=>0);
	open(my $old,'>&',\*STDOUT); close(STDOUT); open(STDOUT,'>','/dev/null');
	my $r=$s->snmp_check_table_cols(\%d,\%v);
	close(STDOUT); open(STDOUT,'>&',$old);
	is(join(';',sort @c),'G .1.3.6.1.4.1.5.0 161;G .1.3.6.1.4.1.5.0 2222;T X::t 161;T X::t 2222','snmp_check_table_cols: cada clave en su puerto');
	is(join(',',map { $v{$_} } sort keys %v),'1,1,1,1','snmp_check_table_cols: marca las cuatro claves');
	ok(exists $r->{'X::t@2222'}{'c'},'snmp_check_table_cols: columnas con la clave con puerto');
	ok(! exists $d{'remote_port'},'snmp_check_table_cols: no deja remote_port en el equipo');
}

#--- fin de la MIB en v2c. MIB simulada: labLabel.1-3, labValue.1-3 y nada mas
{
	package FakeVar; sub tag { $_[0][0] } sub iid { $_[0][1] } sub val { $_[0][2] } sub type { $_[0][3] }
	package FakeSess; our $n=0;
	sub getnext { my ($self,$vl)=@_; die "BUCLE\n" if (++$n>20);
		foreach my $v (@$vl) { if ($v->[1] eq '') { @$v=($v->[0],'1',10,'GAUGE'); } elsif ($v->[1]<3) { @$v=($v->[0],$v->[1]+1,($v->[1]+1)*10,'GAUGE'); }
			elsif ($v->[0] eq 'labLabel') { @$v=('labValue',1,10,'GAUGE'); }
			else { $v->[2]='No more variables left in this MIB View (It is past the end of the MIB tree)'; } bless $v,'FakeVar'; }
		return map { $_->[2] } @$vl; }
	package main;
	no warnings 'redefine';
	local *SNMP::VarList::new = sub { my $c=shift; return [ map { [$_->[0],'','',''] } @_ ]; };
	$SESSION = bless { ErrorNum=>0, ErrorStr=>'' },'FakeSess';
	foreach my $o ('labValue','labLabel_labValue') {
		$FakeSess::n=0; my $r=eval { $s->core_snmp_table({%B,oid=>$o}) };
		my $want=($o eq 'labValue') ? '1:@:10 2:@:20 3:@:30' : '1:@:10:@:10 2:@:20:@:20 3:@:30:@:30';
		is($@,'',"fin de la MIB ($o): termina");
		is(join(' ',@{$r||[]}),$want,"fin de la MIB ($o): la ultima fila conserva su valor");
	}
	$SESSION=undef;
}

#--- provision: definiciones simuladas
my %DEF=(
	esc  => {cfg=>1,oid=>'.1.3.6.1.4.1.5.2.0',myrange=>'.1.3.6.1.4.1.5.2.0',params=>$P2222},
	esc0 => {cfg=>1,oid=>'.1.3.6.1.4.1.5.2.0',myrange=>'.1.3.6.1.4.1.5.2.0',params=>''},
	tab  => {cfg=>2,oid=>'.1.3.6.1.4.1.5.1.1.3.IID',myrange=>'X::t',params=>$P2222,get_iid=>'labLabel'},
	tab0 => {cfg=>2,oid=>'.1.3.6.1.4.1.5.1.1.3.IID',myrange=>'X::t',params=>'',get_iid=>'labLabel'},
	esp  => {cfg=>3,oid=>'labLabel_labValue',myrange=>'X::t',params=>$P2222,items=>'items_fx(c)'},
);
{
	package FakeStore; sub new { bless {},shift }
	sub get_from_db { my ($self,$dbh,$what,$from,$where)=@_;
		return [] if ($from ne 'cfg_monitor_snmp');
		my ($st)=(defined $where) ? ($where =~ /subtype='(\w+)'/) : ();
		my @r=();
		foreach my $k ($st ? ($st) : sort keys %DEF) {
			my %d=(subtype=>$k,enterprise=>5,esp=>'o1',items=>'v',module=>'mod_snmp_get',mode=>'GAUGE',descr=>$k,label=>$k,oidn=>'x',lapse=>300,include=>1,%{$DEF{$k}});
			push @r,[ map { defined $d{$_} ? $d{$_} : '' } split(/,/,$what) ]; }
		return \@r; }
}
my $p=ProvisionLite->new(snmp=>$s,istore=>FakeStore->new(),dbh=>1,cfg=>{});
my %D=(ip=>'192.0.2.1',host_ip=>'192.0.2.1',name=>'e',full_name=>'e',community=>'x',version=>2);

is(ports(sub { $p->apply_metric_snmp_class1({subtype=>'esc'},\%D) }),'2222','clase 1 con remote_port: se valida en 2222');
is(ports(sub { $p->apply_metric_snmp_class1({subtype=>'esc0'},\%D) }),'161','clase 1 sin remote_port: 161');
is(ports(sub { $p->apply_metric_snmp_class3({subtype=>'esp'},\%D) }),'2222','clase 3 con remote_port: se valida en 2222');
is(ports(sub { $p->items_fx(\%D,'labValue','c',$P2222) }),'2222','items_fx con remote_port: 2222');
{
	my @h=(); no warnings 'redefine';
	local *Crawler::SNMP::snmp_get_iid = sub { push @h,$_[0]->snmp_port($_[1]); return {}; };
	local *Crawler::SNMP::_oid_prepare = sub { return 'labValue'; };
	$p->apply_metric_snmp_class2({subtype=>'tab'},\%D); $p->apply_metric_snmp_class2({subtype=>'tab0'},\%D);
	is(join(',',@h),'2222,161','clase 2: las instancias, en el puerto de cada metrica');
}
$p->get_check_vectors();
is(join(' ',sort keys %{$ProvisionLite::SNMP_CHECK_VECTOR{5}}),'.1.3.6.1.4.1.5.2.0 .1.3.6.1.4.1.5.2.0@2222 X::t X::t@2222','asistente: una clave por range y puerto');
is(join(' ',map { $_->{'subtype'} } @{$ProvisionLite::METRICS2DEVICE{'X::t@2222'}}),'esp tab','asistente: las metricas del 2222, con su clave');
is(join(' ',map { $_->{'subtype'} } @{$ProvisionLite::METRICS2DEVICE{'X::t'}}),'tab0','asistente: las del 161, con la suya');

done_testing();
