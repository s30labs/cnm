#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba de reset_check_vectors (cnm-docs, REG-CNM-Deuda 4.179): entre un equipo y el siguiente
# de una misma provision, el asistente pone a 0 las familias SNMP, de latencia y de agente. Se
# provisionan varios equipos asi en prov_do_set_device_metric (ProvisionLite.pm), en el script
# prov_device_app_metrics y en el asistente de cnm-control (Kind/Device.pm). Sin red ni base de
# datos: el store y el agente son simulados.
#
#   perl t/PROV_check_vectors.t      (desde /opt/crawler/bin)
#------------------------------------------------------------------------------
use lib "/opt/crawler/bin";
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use ProvisionLite;
{ no warnings 'redefine'; *ProvisionLite::log = sub { }; }

#=== A: reset_check_vectors pone a 0 las tres familias ======================================
%ProvisionLite::SNMP_CHECK_VECTOR = ( 9 => { 'a'=>1, 'b'=>1 } );
%ProvisionLite::LATENCY_CHECK_VECTOR = ( 'icmp'=>1 );
%ProvisionLite::XAGENT_CHECK_VECTOR = ( 'r1'=>1, 'r2'=>1 );
ProvisionLite->reset_check_vectors();
is_deeply(\%ProvisionLite::SNMP_CHECK_VECTOR, { 9 => { 'a'=>0, 'b'=>0 } }, 'reset: las familias SNMP, a 0');
is_deeply(\%ProvisionLite::LATENCY_CHECK_VECTOR, { 'icmp'=>0 }, 'reset: las de latencia, a 0');
is_deeply(\%ProvisionLite::XAGENT_CHECK_VECTOR, { 'r1'=>0, 'r2'=>0 }, 'reset: las de agente, a 0 (4.179)');

#=== B: dos equipos seguidos, como en una provision de varios ===============================
my $TMP = tempdir(CLEANUP=>1);
my $C0 = "$TMP/wmi-check";
{ open(my $h,'>',$C0) or die; print $h "#\n"; close($h); }
my $Q0 = "$C0,[-n;IP;;2]:[-u;Usuario;\$sec.wmi.user;1]:[-p;Clave;\$sec.wmi.pwd;1]";
my @DB = (
	{ subtype=>'xagt_perf', myrange=>$Q0, descr=>'PERF', lapse=>300, include=>1, cfg=>1, script=>'linux_metric_wmi_perfOS.pl', params=>'[-n;IP;;2]' },
	{ subtype=>'xagt_disk', myrange=>$Q0, descr=>'DISK', lapse=>300, include=>0, cfg=>2, script=>'linux_metric_wmi_disk.pl', params=>'[-n;IP;;2]' },
);
my @INSERTS = ();
{
	package FakeStoreV; sub new { bless {},shift }
	sub get_from_db { my ($self,$dbh,$what,$from,$where)=@_;
		if ($from eq 'cfg_monitor_agent') { return [ map { my $r=$_; [ map { my $c=$_; $c =~ s/^.* as //; $c eq 'proxy_type' ? 'linux' : $c eq 'module' ? 'mod_xagent_get' : $c eq 'apptype' ? 'SO.WINDOWS' : $r->{$c} } split(/,/,$what) ] } @DB ]; }
		return []; }
	# 192.0.2.1 has WMI credentials; 192.0.2.2 has none
	sub get_device_credentials { return { '192.0.2.1' => { '$sec.wmi.user'=>'u', '$sec.wmi.pwd'=>'p' } }; }
	sub insert_to_db { my ($self,$dbh,$t,$d)=@_; push @INSERTS, "$t:$d->{subtype}" if ($t eq 'prov_default_metrics2device'); }
	package FakeXagentV; sub new { bless { runs=>0 },shift }
	sub timeout { }
	sub _compose_params { my ($s,$p,$ip,$cr)=@_; my @o=(); while ($p =~ /\[(.*?);(.*?);(.*?);(.*?)\]/g) { my ($k,$v,$t)=($1,$3,$4); $v = $cr->{$ip}{$v} if (exists $cr->{$ip}{$v}); $v = $ip if ($t==2); push @o, "$k $v"; } return join(' ',@o); }
	sub exec_vector { }
	sub execScript { $_[0]{runs}++; return [ '1' ]; }
}
my $X = FakeXagentV->new();
my $PL = ProvisionLite->new(istore=>FakeStoreV->new(), dbh=>1, cfg=>{}, xagent=>$X);
{ no warnings 'redefine'; *ProvisionLite::check_icmp = sub { return (1,''); }; *ProvisionLite::chk_conex = sub { return ($_[1],1); }; }

$PL->get_check_vectors();
# The first device answers WMI: its gate is 1 and the family goes to its assistant
$PL->reset_check_vectors();
$PL->prov_device_app_metrics_xagent([], { id_dev=>7, ip=>'192.0.2.1', entity=>0 });
is($X->{runs}, 1, 'el _check del primer equipo se ejecuta');
is_deeply([ sort @INSERTS ], [ 'prov_default_metrics2device:xagt_disk', 'prov_default_metrics2device:xagt_perf' ], 'el primer equipo, con credencial WMI: la familia entra');
# The second one has no WMI credentials: its _check is skipped, and its gate must be 0, not the one of the first
@INSERTS=();
$PL->reset_check_vectors();
$PL->prov_device_app_metrics_xagent([], { id_dev=>8, ip=>'192.0.2.2', entity=>0 });
is($X->{runs}, 1, 'el _check del segundo, sin credenciales, se salta');
is_deeply([ @INSERTS ], [], 'el segundo equipo no hereda la puerta del primero: nada de la familia (4.179)');

done_testing();
