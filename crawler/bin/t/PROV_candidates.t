#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba de la fase 1 del asistente: deteccion por familia (ProvisionLite::Candidates y su uso en
# get_check_vectors y prov_device_app_metrics_xagent; cnm-docs, PROY-CNM-Metricas-Nuevas-Plan 4.5,
# D1 a D4). Sin red ni base de datos: el store y el agente son simulados.
#
#   perl t/PROV_candidates.t      (desde /opt/crawler/bin)
#------------------------------------------------------------------------------
use lib "/opt/crawler/bin";
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use ProvisionLite;
use ProvisionLite::Candidates qw(TOKEN wants_candidates candidate_line candidates_text set_candidates_path parse_check_output split_xagent_rows);
{ no warnings 'redefine'; *ProvisionLite::log = sub { }; }

my $SVC = 'linux_metric_wmi_services.pl';
my $P = sub { my $f=shift; return "[-n;IP;;2]:[-u;User;\$sec.wmi.user;0]:[-p;Clave;\$sec.wmi.pwd;1]:[-i;Indice;Name;0]:[-f;Filtro;$f;0]"; };

#=== A: las funciones =====================================================================
is(TOKEN, '$cnm.candidatas', 'el valor que pide las candidatas');
ok(wants_candidates('wmi-check,[-n;IP;;2]:[-l;Candidatas;$cnm.candidatas;0]'), 'D1: un myrange con $cnm.candidatas pide candidatas');
ok(! wants_candidates('wmi-check,[-n;IP;;2]:[-u;Usuario;$sec.wmi.user;1]'), 'D1: uno sin el no');
ok(! wants_candidates(''), 'D1: vacio, no');
is(candidate_line('custom_562367a7', $P->('MSSQLSERVER')), "custom_562367a7\t-i=Name\t-f=MSSQLSERVER", 'candidate_line: sin la IP, sin la clave y sin los $sec');
is(candidate_line('x1', '[-p;Clave;miclave;1]:[-f;Filtro;"HRMDISPNT etpa";0]'), "x1\t-f=HRMDISPNT etpa", 'candidate_line: una clave escrita (tipo 1) no sale; las comillas se quitan');
is(candidate_line('x2', "[-f;Filtro;a\tb;0]"), "x2\t-f=a b", 'candidate_line: sin tabuladores dentro de un valor');
is(candidates_text([ { subtype=>'a', params=>'[-f;F;A;0]' }, { subtype=>'b', params=>'[-f;F;B;0]' } ]), "a\t-f=A\nb\t-f=B\n", 'candidates_text: una linea por candidata');
is(set_candidates_path('-n 1.1.1.1 -l $cnm.candidatas -v', '/tmp/x'), '-n 1.1.1.1 -l /tmp/x -v', 'set_candidates_path: la ruta en lugar del valor');
is_deeply([ parse_check_output([ '1', 'custom_562367a7', ' xagt_004511 ', 'OSType=18', '' ]) ], [ '1', { custom_562367a7=>1, xagt_004511=>1 } ], 'parse_check_output: la puerta y los subtipos (lo que no es una palabra se ignora)');
is_deeply([ parse_check_output([ 'error' ]) ], [ undef, {} ], 'parse_check_output: sin numero en la primera linea, sin puerta');
is_deeply([ parse_check_output([]) ], [ undef, {} ], 'parse_check_output: sin salida');

# The definitions: a family that does not ask (wmi-check of the other WMI scripts), one that asks
# (services), copies of the console with the same script, a copy of another script, a cfg 2
my $R0 = 'wmi-check,[-n;IP;;2]:[-u;Usuario;$sec.wmi.user;1]:[-p;Clave;$sec.wmi.pwd;1]';
my $R1 = $R0.':[-l;Candidatas;$cnm.candidatas;0]';
my @ROWS = (
	{ subtype=>'xagt_perf', myrange=>$R0, descr=>'PERF', lapse=>300, include=>1, cfg=>1, script=>'linux_metric_wmi_perfOS.pl', params=>'[-n;IP;;2]' },
	{ subtype=>'xagt_disk', myrange=>$R0, descr=>'DISK', lapse=>300, include=>0, cfg=>2, script=>'linux_metric_wmi_disk.pl', params=>'[-n;IP;;2]' },
	{ subtype=>'xagt_004511', myrange=>$R1, descr=>'WMI - SERVICIO SNMP', lapse=>300, include=>0, cfg=>1, script=>$SVC, params=>$P->('SNMP') },
	{ subtype=>'xagt_004510', myrange=>$R1, descr=>'WMI - SERVICIO', lapse=>300, include=>0, cfg=>2, script=>$SVC, params=>'' },
	{ subtype=>'custom_562367a7', myrange=>'', descr=>'Service MSSQLSERVER', lapse=>300, include=>0, cfg=>1, script=>$SVC, params=>$P->('MSSQLSERVER') },
	{ subtype=>'custom_aaaa0001', myrange=>'', descr=>'Service Spooler', lapse=>300, include=>1, cfg=>1, script=>$SVC, params=>$P->('Spooler') },
	{ subtype=>'custom_bbbb0002', myrange=>'', descr=>'Otro script', lapse=>300, include=>1, cfg=>1, script=>'linux_metric_otro.pl', params=>'' },
	{ subtype=>'custom_cccc0003', myrange=>'', descr=>'Servicios con instancias', lapse=>300, include=>1, cfg=>2, script=>$SVC, params=>'' },
);
my ($m2d,$cand,$ranges) = split_xagent_rows(\@ROWS);
is_deeply([ sort keys %$ranges ], [ sort ($R0, $R1) ], 'split: un _check por myrange');
is_deeply($m2d->{$R0}, [ { type=>'xagent', subtype=>'xagt_perf', descr=>'PERF', lapse=>300, include=>1 }, { type=>'xagent', subtype=>'xagt_disk', descr=>'DISK', lapse=>300, include=>0 } ],
			 'split: la familia que no se apunta, como siempre (todas sus metricas, cfg 1 y 2, con su include, en su orden)');
is_deeply([ map { $_->{subtype} } @{$m2d->{$R1}} ], [ 'xagt_004510' ], 'split: de la familia apuntada, la cfg 2 sigue el camino de siempre (D3)');
is_deeply([ map { $_->{subtype} } @{$cand->{$R1}} ], [ 'xagt_004511', 'custom_562367a7', 'custom_aaaa0001' ], 'split: candidatas = las cfg 1 de su myrange y las copias cfg 1 del mismo script (D3)');
ok(! exists $cand->{$R0}, 'split: la familia que no se apunta no tiene candidatas');
is_deeply({ map { $_->{subtype} => $_->{include} } @{$cand->{$R1}} }, { xagt_004511=>0, custom_562367a7=>0, custom_aaaa0001=>0 }, 'split: ninguna candidata marcada, aunque su include sea 1 (D4)');
is($cand->{$R1}[1]{params}, $P->('MSSQLSERVER'), 'split: la candidata lleva sus parametros');
{ my @r2 = (@ROWS, { %{$ROWS[2]}, myrange=>$R1.':[-x;X;1;0]' });
  my (undef,$c2) = split_xagent_rows(\@r2);
  is(scalar(@{$c2->{$R1.':[-x;X;1;0]'}}), 3, 'split: dos myrange apuntados con el mismo script: cada uno tiene sus copias, una vez'); }

#=== B: en ProvisionLite, con store y agente simulados =====================================
my $TMP = tempdir(CLEANUP=>1);
# The _check of each family: a file that exists (the assistant skips the ones that do not)
my ($C0,$C1) = ("$TMP/wmi-check", "$TMP/wmi-check-svc");
foreach my $f ($C0,$C1) { open(my $h,'>',$f) or die; print $h "#\n"; close($h); }
my $Q0 = "$C0,[-n;IP;;2]:[-u;Usuario;\$sec.wmi.user;1]:[-p;Clave;\$sec.wmi.pwd;1]";
my $Q1 = "$C1,[-n;IP;;2]:[-u;Usuario;\$sec.wmi.user;1]:[-p;Clave;\$sec.wmi.pwd;1]:[-l;Candidatas;\$cnm.candidatas;0]";
my @DB = map { { %$_, myrange => ($_->{myrange} eq $R0 ? $Q0 : $_->{myrange} eq $R1 ? $Q1 : '') } } @ROWS;
my @USED = ('custom_562367a7');
my @INSERTS = ();
my $ASKED_METRICS = 0;
{
	package FakeStore; sub new { bless {},shift }
	sub get_from_db { my ($self,$dbh,$what,$from,$where)=@_;
		if ($from eq 'cfg_monitor_agent') { return [ map { my $r=$_; [ map { my $c=$_; $c =~ s/^.* as //; $c eq 'proxy_type' ? 'linux' : $c eq 'module' ? 'mod_xagent_get' : $c eq 'apptype' ? 'SO.WINDOWS' : $r->{$c} } split(/,/,$what) ] } @DB ]; }
		if ($from eq 'metrics') { $ASKED_METRICS++; return [ map { [ $_ ] } @USED ]; }
		return []; }
	our $NOCRED=0;
	sub get_device_credentials { return $NOCRED ? {} : { '192.0.2.1' => { '$sec.wmi.user'=>'u', '$sec.wmi.pwd'=>'p' } }; }
	sub insert_to_db { my ($self,$dbh,$t,$d)=@_; push @INSERTS, "$t:$d->{subtype}:$d->{include}" if ($t eq 'prov_default_metrics2device'); }
	package FakeXagent; sub new { bless { runs=>[] },shift }
	sub timeout { }
	sub _compose_params { my ($s,$p,$ip,$cr)=@_; my @o=(); while ($p =~ /\[(.*?);(.*?);(.*?);(.*?)\]/g) { my ($k,$v,$t)=($1,$3,$4); $v = $cr->{$ip}{$v} if (exists $cr->{$ip}{$v}); $v = $ip if ($t==2); push @o, "$k $v"; } return join(' ',@o); }
	sub exec_vector { $_[0]{ev}=$_[1]; }
	our %OUT=();
	sub execScript { my $s=shift; my $ev=$s->{ev}; my $c='';
		if ($ev->{params} =~ /-l (\S+)/) { if (open(my $h,'<',$1)) { local $/; $c=<$h>; close($h); } }
		push @{$s->{runs}}, { script=>$ev->{file_script}, params=>$ev->{params}, cands=>$c };
		return $OUT{$ev->{file_script}} || [ '0' ]; }
}
my $X = FakeXagent->new();
my $PL = ProvisionLite->new(istore=>FakeStore->new(), dbh=>1, cfg=>{}, xagent=>$X);
{ no warnings 'redefine'; *ProvisionLite::check_icmp = sub { return (1,''); }; *ProvisionLite::chk_conex = sub { return ($_[1],1); }; }

$PL->get_check_vectors();
is_deeply([ map { $_->{subtype} } @{$ProvisionLite::METRICS2DEVICE{$Q0}} ], [ 'xagt_perf', 'xagt_disk' ], 'get_check_vectors: la familia no apuntada, como siempre');
is_deeply([ map { $_->{subtype} } @{$ProvisionLite::XAGENT_CANDIDATES{$Q1}} ], [ 'xagt_004511', 'custom_562367a7', 'custom_aaaa0001' ], 'get_check_vectors: las candidatas de la apuntada');
is_deeply({ map { $_->{subtype} => $_->{include} } @{$ProvisionLite::XAGENT_CANDIDATES{$Q1}} }, { xagt_004511=>0, custom_562367a7=>0, custom_aaaa0001=>0 }, 'get_check_vectors: ninguna marcada, tampoco la que ya se usa (D4)');
is($ASKED_METRICS, 0, 'get_check_vectors: no consulta las metricas en uso');

# The _check of the family says: WMI answers, and of the candidates, MSSQLSERVER (in any case)
%FakeXagent::OUT = ( $C0 => [ '1' ], $C1 => [ '1', 'custom_562367a7' ] );
@INSERTS=(); $X->{runs}=[];
$PL->prov_device_app_metrics_xagent([], { id_dev=>7, ip=>'192.0.2.1', entity=>0 });
my ($r1) = grep { $_->{script} eq $C1 } @{$X->{runs}};
my ($r0) = grep { $_->{script} eq $C0 } @{$X->{runs}};
like($r1->{params}, qr{-l /\S*cnm-candidatas-\w+$}, 'D1: el _check apuntado recibe la ruta del fichero de candidatas');
is($r1->{cands}, "xagt_004511\t-i=Name\t-f=SNMP\ncustom_562367a7\t-i=Name\t-f=MSSQLSERVER\ncustom_aaaa0001\t-i=Name\t-f=Spooler\n", 'D2: el fichero, una candidata por linea, sin la IP ni las credenciales');
unlike($r0->{params}, qr/-l/, 'D1: el _check no apuntado no recibe nada nuevo');
my ($path) = ($r1->{params} =~ /-l (\S+)/);
ok(! -e $path, 'el fichero de candidatas se borra despues');
is_deeply([ sort @INSERTS ], [ sort ('prov_default_metrics2device:xagt_perf:1', 'prov_default_metrics2device:xagt_disk:0', 'prov_default_metrics2device:xagt_004510:0', 'prov_default_metrics2device:custom_562367a7:0') ],
			 'asistente: la familia no apuntada entera; de la apuntada, su cfg 2 y solo la candidata que aplica, sin marcar');

# Another device: the WMI _check says no (gate 0): nothing of the family, the candidates neither
%FakeXagent::OUT = ( $C0 => [ '1' ], $C1 => [ '0', 'custom_562367a7' ] );
@INSERTS=();
$PL->prov_device_app_metrics_xagent([], { id_dev=>8, ip=>'192.0.2.1', entity=>0 });
is_deeply([ sort @INSERTS ], [ sort ('prov_default_metrics2device:xagt_perf:1', 'prov_default_metrics2device:xagt_disk:0') ], 'asistente: con la puerta en 0, nada de la familia apuntada');

# A device whose _check does not list any: the family without candidates (only its cfg 2)
%FakeXagent::OUT = ( $C0 => [ '1' ], $C1 => [ '1' ] );
@INSERTS=();
$PL->prov_device_app_metrics_xagent([], { id_dev=>9, ip=>'192.0.2.1', entity=>0 });
is_deeply([ sort @INSERTS ], [ sort ('prov_default_metrics2device:xagt_perf:1', 'prov_default_metrics2device:xagt_disk:0', 'prov_default_metrics2device:xagt_004510:0') ], 'asistente: lo que dijo el _check del equipo anterior no pasa a este');

# A device without WMI credentials, after one where the family found MSSQLSERVER: the assistant
# skips its _check (SIN CREDENCIALES), and what the previous device found does not pass to it
%FakeXagent::OUT = ( $C0 => [ '1' ], $C1 => [ '1', 'custom_562367a7' ] );
$PL->prov_device_app_metrics_xagent([], { id_dev=>10, ip=>'192.0.2.1', entity=>0 });
@INSERTS=(); $FakeStore::NOCRED=1;
$PL->prov_device_app_metrics_xagent([], { id_dev=>11, ip=>'192.0.2.1', entity=>0 });
$FakeStore::NOCRED=0;
is_deeply([ grep { /custom_/ } @INSERTS ], [], 'asistente: un equipo sin credenciales no hereda las candidatas del anterior');

done_testing();
