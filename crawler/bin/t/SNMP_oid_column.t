#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Crawler::SNMP: oid2column (la columna de un OID, sin depender del orden del hash)
# y table_walks (los recorridos de core_snmp_table). REG-CNM-Deuda 4.197 y 4.199.
#------------------------------------------------------------------------------
use lib "/opt/crawler/bin";
use strict;
use Test::More tests => 22;
use List::Util qw(shuffle);
use Crawler::SNMP;

# Columnas de NetScaler (ENT_05951_NETSCALER) y de Packeteer, como las deja _get_oid_mapping
my $NS='.1.3.6.1.4.1.5951.4.1.3.1.1';
my $PK='.1.3.6.1.4.1.2334.2.1.2.2.1';
my %MAP=(
	"$NS.5"  => 'vsvrState',
	"$NS.56" => 'vsvrTotalClients',
	"$NS.58" => 'vsvrClientConnOpenRate',
	"$NS.62" => 'vsvrHealth',
	'.1.3.6.1.4.1.5951.4.1.1.41.8.1.5' => 'sysHealthDiskPerusage',
	"$PK.3"  => 'linkByteCount',
	"$PK.30" => 'linkTotalRxPkts',
	'1.3.6.1.2.1.2.2.1.10' => 'ifInOctets',
	'2.5.4.3' => 'commonName',
);
my $CLI="$NS.56.11.108.98.95.82.68.67.66.45.84.67.80";	# vsvrTotalClients de una instancia

sub mapa { my %h=(); $h{$_}=$MAP{$_} for shuffle(keys %MAP); return \%h; }

# La regla de antes (_oid_prepare hasta 507e182, Crawler/SNMP.pm:4596), con las claves en un orden dado
sub regla_antes { my ($oid,@keys)=@_;
	foreach my $k1 (@keys) {
		if (($k1 !~ /^\.1\.3\.6/) && ($k1 !~ /^1\.3\.6/)) { next; }
		if ($oid =~ /^$k1[\.*|\w*]*/) { return $k1; }
	}
	return undef;
}

#------------------------------------------------------------------------------
# El rojo: con la regla de antes, la columna depende del orden de las claves
is( regla_antes($CLI, "$NS.5", "$NS.56"), "$NS.5",  'rojo: regla de antes, .5 primero: lee vsvrState');
is( regla_antes($CLI, "$NS.56", "$NS.5"), "$NS.56", 'rojo: regla de antes, .56 primero: lee su columna');

#------------------------------------------------------------------------------
# oid2column
is( Crawler::SNMP::oid2column($CLI, \%MAP), "$NS.56", 'cli_tot: .56, no .5');
is( Crawler::SNMP::oid2column("$NS.58.3.1.2.3", \%MAP), "$NS.58", 'open_rate: .58, no .5');
is( Crawler::SNMP::oid2column("$NS.5.3.1.2.3", \%MAP), "$NS.5", 'vsvrState: .5');
is( Crawler::SNMP::oid2column("$NS.56", \%MAP), "$NS.56", 'el OID es la columna entera');
is( Crawler::SNMP::oid2column("$PK.30.7", \%MAP), "$PK.30", 'Packeteer: .30, no .3');
is( Crawler::SNMP::oid2column('.1.3.6.1.4.1.5951.4.1.1.41.8.1.5./flash', \%MAP), '.1.3.6.1.4.1.5951.4.1.1.41.8.1.5', 'instancia de texto (disco de NetScaler)');
is( Crawler::SNMP::oid2column('1.3.6.1.2.1.2.2.1.10.3', \%MAP), '1.3.6.1.2.1.2.2.1.10', 'clave sin punto inicial');
ok( ! defined Crawler::SNMP::oid2column('.1.3.6.1.2.1.2.2.1.10.3', \%MAP), 'OID con punto inicial y clave sin el: no casa (como antes)');
ok( ! defined Crawler::SNMP::oid2column('.1.3.6.1.4.1.5951x4.1.3.1.1.56.1', \%MAP), 'un punto de la clave no casa con otro caracter');
ok( ! defined Crawler::SNMP::oid2column('2.5.4.3.1', \%MAP), 'claves que no empiezan por 1.3.6: no se usan');
ok( ! defined Crawler::SNMP::oid2column("$NS.99.1", \%MAP), 'columna que no esta en el mapa: undef');

my $bien=0;
for my $i (1..200) { $bien++ if (Crawler::SNMP::oid2column($CLI, mapa()) eq "$NS.56"); }
is( $bien, 200, 'cli_tot: .56 en 200 mapas con las claves metidas en orden distinto');

# Con otra semilla de hash en otro proceso (PERL_HASH_SEED)
my $lib=$INC{'Crawler/SNMP.pm'}; $lib=~s/\/Crawler\/SNMP\.pm$//;
my $src=join(',', map { "q{$_}=>q{$MAP{$_}}" } keys %MAP);
my @r=();
for my $seed (1..5) {
	local $ENV{PERL_HASH_SEED}=$seed; local $ENV{PERL_PERTURB_KEYS}=0;
	my $o=`$^X -I$lib -MCrawler::SNMP -e 'my %m=($src); print Crawler::SNMP::oid2column("$CLI",\\%m)' 2>/dev/null`;
	push @r, $o;
}
is( scalar(grep { $_ eq "$NS.56" } @r), 5, "cli_tot: .56 con 5 semillas de hash (@r)");

#------------------------------------------------------------------------------
# table_walks
is_deeply( [Crawler::SNMP::table_walks('ifInOctets_ifOutOctets')], ['ifInOctets_ifOutOctets'], 'sin modulo: un recorrido, como antes');
is_deeply( [Crawler::SNMP::table_walks('QTS-MIB::storagepoolCapacity')], ['QTS-MIB::storagepoolCapacity'], 'una columna con modulo: como antes');
is_deeply( [Crawler::SNMP::table_walks('QTS-MIB::storagepoolCapacity_QTS-MIB::storagepoolFreeSize')], ['QTS-MIB::storagepoolCapacity','QTS-MIB::storagepoolFreeSize'], 'dos columnas con modulo: una por columna');
is_deeply( [Crawler::SNMP::table_walks('vmwVmGuestState_VMWARE-VMINFO-MIB::vmwVmMemSize')], ['vmwVmGuestState','VMWARE-VMINFO-MIB::vmwVmMemSize'], 'modulo en una sola: una por columna');
is_deeply( [Crawler::SNMP::table_walks('a_b','M::c_d')], ['a_b','M::c','d'], 'varias listas: solo se parte la que lleva modulo');
isnt( (Crawler::SNMP::table_walks('NS-ROOT-MIB::vsvrTotalPktsSent_NS-ROOT-MIB::vsvrTotalPktsRecvd'))[0], 'NS-ROOT-MIB::vsvrTotalPktsSent_NS-ROOT-MIB::vsvrTotalPktsRecvd', 'rojo: la peticion de antes no sale tal cual');
is( scalar(Crawler::SNMP::table_walks()), 0, 'sin listas: nada');
