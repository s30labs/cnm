#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of CNMControl::PluginTest and "cnm-control plugin test" (20261209-cnmcontrol-0010 and 0011;
# PROY-CNM-Metricas-Nuevas-Plan, N2): the metrics of a descriptor, run as the crawler runs them,
# checked against what the descriptor declares. Without the engine: the descriptions, the checks
# (each one, red), the run with a fake Crawler::Xagent, and the errors of the command that come
# before the database. The run against the database is in the test of the patch (D11).
#
#   cd /opt/cnm/control && perl t/CTL_plugin_test.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use JSON;
use CNMControl::Plugin;
use CNMControl::PluginTest;

sub dc { return JSON->new->decode(JSON->new->encode($_[0])); }
my $SN = 'linux_metric_tcp_check.pl';
my $D = {
	version=>1, plugin=>'tcp-check', module=>'linux_metric_tcp_check',
	script=>{ name=>$SN, timeout=>'20',
				 params=>[ { prefix=>'-n', descr=>'IP', type=>'ip' }, { prefix=>'-p', descr=>'Puerto' }, { prefix=>'-t', descr=>'Timeout', default=>'2' },
							  { prefix=>'-k', descr=>'Clave', type=>'secret', default=>'$sec.x.pwd' } ] },
	defaults=>{ apptype=>'IPSERV.WWW', range=>'tcp-check' },
	metrics=>[
		{ subtype=>'xagt_004010', description=>'TIEMPO 80', items=>'T (segs)', values=>{ '-p'=>'80' } },
		{ subtype=>'xagt_004011', description=>'ESTADO 80', tag=>'002', esp=>'MAP(1)(1,0,0)|MAP(2)(0,1,0)|MAP(3)(0,0,1)',
		  items=>'Ok(1)|Unknown(2)|Nok(3)', values=>{ '-p'=>'80' } },
		{ subtype=>'xagt_004012', description=>'TIEMPO 443', items=>'T (segs)', values=>{ '-p'=>'443' }, omit=>['-k'] },
	] };
is_deeply(CNMControl::Plugin::validate($D), [], 'el descriptor de la prueba es valido');

#=== descs =========================================================================
my ($ds,$sk,$e) = CNMControl::PluginTest::descs($D, [], [], '10.0.0.1');
is($e, undef, 'descs: sin error');
is(scalar(@$ds), 3, 'descs: las 3 metricas');
is_deeply($sk, [], 'descs: ninguna sin probar');
my %d0 = %{$ds->[0]};
is_deeply([ @d0{qw(host_ip subtype tag items esp cfg iid id_proxy module timeout)} ],
			 [ '10.0.0.1', 'xagt_004010', '001', 'T (segs)', 'o1', '1', 'ALL', '1', 'mod_xagent_get', '20' ],
			 'descs: los campos que usa la ejecucion (como work_xagent), con el timeout del script');
is($ds->[0]{params}, '[-n;IP;;2]:[-p;Puerto;80;0]:[-t;Timeout;2;0]:[-k;Clave;$sec.x.pwd;1]', 'descs: los parametros, como build');
is($ds->[0]{md5par}, $ds->[1]{md5par}, 'descs: dos metricas con los mismos parametros, el mismo md5par');
isnt($ds->[0]{md5par}, $ds->[2]{md5par}, 'descs: otros parametros, otro md5par');
($ds) = CNMControl::PluginTest::descs($D, ['xagt_004011'], [], '10.0.0.1');
is_deeply([ map { $_->{subtype} } @$ds ], ['xagt_004011'], 'descs --metric: solo esa');
like(CNMControl::PluginTest::check_metrics([ $D ], ['xagt_009999']), qr/--metric xagt_009999: no es una metrica del plugin \(tiene xagt_004010, xagt_004011, xagt_004012\)/, 'check_metrics: una que no existe, error');
{ my $A = { version=>2, plugin=>'tcp-check', module=>'linux_app_x', script=>{ name=>'x.pl', params=>[] }, apps=>[ { aname=>'a', name=>'A' } ] };
  is(CNMControl::PluginTest::check_metrics([ $A, $D ], ['xagt_004011']), undef, 'check_metrics: con dos descriptores, la metrica de uno vale (el otro solo tiene aplicaciones)');
  like(CNMControl::PluginTest::check_metrics([ $A ], ['xagt_004011']), qr/no es una metrica del plugin \(tiene ninguna\)/, 'check_metrics: un plugin sin metricas');
  is(CNMControl::PluginTest::check_metrics([ $D ], []), undef, 'check_metrics: sin --metric, nada');
  my ($x) = CNMControl::PluginTest::descs($A, ['xagt_004011'], [], '10.0.0.1');
  is_deeply($x, [], 'descs: --metric de otro descriptor, ninguna en este');
  # --set is for the metrics tested: the descriptor of an application (wmi-services has one) does not
  # take it (found in wwcnmprd03, 21-dic-2026: plugin test wmi-services --set -f=... failed)
  my ($y,undef,$ye) = CNMControl::PluginTest::descs($A, ['xagt_004011'], ['-p=8080'], '10.0.0.1');
  is_deeply([ $y, $ye ], [ [], undef ], 'descs --set: el descriptor de una aplicacion, sin metricas que probar, no lo toma');
  ($y,undef,$ye) = CNMControl::PluginTest::descs($A, [], ['-p=8080'], '10.0.0.1');
  is_deeply([ $y, $ye ], [ [], undef ], 'descs --set sin --metric: el de una aplicacion tampoco');
  ($y,undef,$ye) = CNMControl::PluginTest::descs($D, ['xagt_004011'], ['-x=1'], '10.0.0.1');
  like($ye, qr/--set -x: el script no tiene ese parametro/, 'descs --set: en el descriptor de las metricas probadas, un parametro que no existe sigue siendo un error');
  my $E = { version=>1, plugin=>'tcp-check', module=>'linux_metric_y', script=>{ name=>'y.pl', params=>[ { prefix=>'-n', descr=>'IP', type=>'ip' } ] },
				defaults=>{ apptype=>'IPSERV.WWW' }, metrics=>[ { subtype=>'xagt_009001', description=>'Y' } ] };
  ($y,undef,$ye) = CNMControl::PluginTest::descs($E, ['xagt_004011'], ['-p=8080'], '10.0.0.1');
  is_deeply([ $y, $ye ], [ [], undef ], 'descs --set con --metric de otro descriptor: el de otro script, con metricas que no se prueban, no lo toma'); }
($ds) = CNMControl::PluginTest::descs($D, [], ['-p=8080'], '10.0.0.1');
is_deeply([ map { $_->{params} =~ /\[-p;Puerto;(\d+);0\]/ ? $1 : 'x' } @$ds ], ['8080','8080','8080'], 'descs --set -p=8080: en todas');
(undef,undef,$e) = CNMControl::PluginTest::descs($D, [], ['-x=1'], '10.0.0.1');
like($e, qr/--set -x: el script no tiene ese parametro \(tiene -k, -n, -p, -t\)/, '--set de un parametro que no existe, error');
(undef,undef,$e) = CNMControl::PluginTest::descs($D, [], ['-n=1.2.3.4'], '10.0.0.1');
like($e, qr/--set -n: es la IP del dispositivo/, '--set de la IP, error');
(undef,undef,$e) = CNMControl::PluginTest::descs($D, [], ['-p'], '10.0.0.1');
like($e, qr/--set -p: tiene que ser PREFIJO=VALOR/, '--set sin =, error');
{ my $d = dc($D); $d->{metrics}[2]{disabled} = ['-t'];
  my ($x) = CNMControl::PluginTest::descs($d, ['xagt_004012'], ['-t=5'], '10.0.0.1');
  like($x->[0]{params}, qr/\[-t;Timeout;5;0\]/, '--set de un parametro desactivado en una metrica: se activa para la prueba'); }
{ my $d = dc($D); $d->{metrics}[1]{cfg} = '2';
  my ($x,$s) = CNMControl::PluginTest::descs($d, [], [], '10.0.0.1');
  is(scalar(@$x), 2, 'una metrica con instancias (cfg 2) no se prueba');
  like($s->[0], qr/xagt_004011: metrica con instancias \(cfg 2\)/, 'y se dice'); }
is_deeply(dc($D), $D, 'descs no cambia el descriptor');

{ my ($x,$s2,$e2) = CNMControl::PluginTest::descs($D, [], ['-k=miclave'], '10.0.0.1');
  like($e2, qr/--set -k: es una credencial; su valor tiene que ser \$sec\.<tipo>\.user o \$sec\.<tipo>\.pwd/, '--set de una credencial con una clave: error (no se escribe en la orden)');
  ($x,$s2,$e2) = CNMControl::PluginTest::descs($D, [], ['-k=$sec.ssh.pwd'], '10.0.0.1');
  is($e2, undef, '--set de una credencial con $sec: vale'); }
{ my $d = dc($D); $d->{metrics}[0]{mode}='COUNTER'; $d->{metrics}[0]{esp}='o1*8';
  my ($x,$s2) = CNMControl::PluginTest::descs($d, [], [], '10.0.0.1');
  is(scalar(@$x), 2, 'COUNTER con esp que no es solo oN: no se prueba');
  like($s2->[0], qr/xagt_004010: COUNTER con esp o1\*8: el motor necesita la lectura anterior/, 'y se dice');
  $d->{metrics}[0]{esp}='o1';
  ($x,$s2) = CNMControl::PluginTest::descs($d, [], [], '10.0.0.1');
  is(scalar(@$x), 3, 'COUNTER con esp o1: si se prueba (el motor no usa la lectura anterior)'); }
{ my $d = dc($D); $d->{version}=2; $d->{apps}=[ { aname=>'app_x', name=>'X' } ];
  my ($x,$s2) = CNMControl::PluginTest::descs($d, [], [], '10.0.0.1');
  is(scalar(@$x), 3, 'con una aplicacion: las metricas se prueban');
  like(join(' | ', @$s2), qr/aplicacion app_x: las aplicaciones no se prueban en esta version/, 'y la aplicacion se dice que no');
  ($x,$s2) = CNMControl::PluginTest::descs($d, ['xagt_004010'], [], '10.0.0.1');
  is_deeply($s2, [], 'con --metric, no se habla de las aplicaciones'); }

{ my $d = dc($D); $d->{metrics}[0]{params} = '[-n;IP;;2]:[-p;Puerto;80;0]';
  my (undef,undef,$e2) = CNMControl::PluginTest::descs($d, [], ['-p=8080'], '10.0.0.1');
  like($e2, qr/--set: xagt_004010 lleva "params" escrito en el descriptor, y --set no lo cambia/, '--set con params escrito en la metrica: error (no se aplicaria)');
  (undef,undef,$e2) = CNMControl::PluginTest::descs($d, ['xagt_004011'], ['-p=8080'], '10.0.0.1');
  is($e2, undef, '--set: si la metrica con params escrito no se prueba, no importa');
  my ($y,undef,$e3) = CNMControl::PluginTest::descs($d, [], [], '10.0.0.1');
  is($e3, undef, 'params escrito sin --set: se prueba lo que dice');
  $d = dc($D); $d->{defaults}{params} = '[-n;IP;;2]';
  (undef,undef,$e2) = CNMControl::PluginTest::descs($d, ['xagt_004012'], ['-p=1'], '10.0.0.1');
  like($e2, qr/--set: xagt_004012 lleva "params" escrito/, '--set con params escrito en defaults: error'); }

#=== tags ==========================================================================
is_deeply(CNMControl::PluginTest::tags("<001> TCP Port (80) Latency = 0.002\n<002> TCP Port (80) Status = 1\n[001][x]evento\nbasura\n"),
			 { '001'=>'0.002', '002'=>'1' }, 'tags: las lineas <tag> ... = valor; no las de evento ni otras');
is_deeply(CNMControl::PluginTest::tags("<001> Vacio = \n"), { '001'=>'' }, 'tags: un valor vacio');
is_deeply(CNMControl::PluginTest::tags(undef), {}, 'tags: sin salida');

#=== check_metric ==================================================================
($ds) = CNMControl::PluginTest::descs($D, [], [], '10.0.0.1');
my ($m1,$m2) = @$ds;
my $OUT = "<001> Latency = 0.002\n<002> Status = 1\n";
sub chk { my ($m,$r)=@_; return join(' | ', @{ CNMControl::PluginTest::check_metric($m, { err_num=>0, err_str=>'[OK]', stdout=>$OUT, values=>['0.002'], %$r }) }); }
is(chk($m1, {}), '', 'check: todo bien, ningun problema');
is(chk($m2, { values=>[1,0,0] }), '', 'check: MAP bien (3 items, 3 valores)');
like(chk($m1, { err_num=>100, err_str=>'por STDERR RC=fallo' }), qr/el script da error \(por STDERR RC=fallo\)/, 'check rojo: el script da error');
like(chk($m1, { stdout=>"<002> Status = 1\n" }), qr/su salida no trae <001> \(trae <002>\)/, 'check rojo: falta su etiqueta');
like(chk($m1, { stdout=>"nada\n" }), qr/su salida no trae <001> \(no trae ninguna etiqueta\)/, 'check rojo: ninguna etiqueta');
like(chk($m2, { values=>[1,0] }), qr/da 2 valores y la metrica tiene 3 items/, 'check rojo: menos valores que items');
like(chk($m1, { values=>[] }), qr/da 0 valores y la metrica tiene 1 items/, 'check rojo: sin valores');
like(chk($m1, { values=>['-1'] }), qr/v1 sin dato \(-1\)/, 'check rojo: -1 (valor vacio en la salida)');
like(chk($m1, { values=>['U'] }), qr/v1 sin dato \(U\)/, 'check rojo: U');
like(chk($m1, { values=>['abc'] }), qr/v1 no es un numero \(abc\)/, 'check rojo: no es un numero');
is(chk($m1, { values=>['1.5e-3'] }), '', 'check: notacion cientifica vale');
like(chk($m2, { values=>[0,0,0], stdout=>"<002> Status = 7\n" }), qr/<002> da 7, que no es ninguno de los valores de esp \(1, 2, 3\)/, 'check rojo: un valor que MAP no tiene');
{ my %m = %$m2; $m{esp} = 'MAP(1)(1,0,0)|o2';
  is(chk(\%m, { values=>[1,0,0], stdout=>"<002> Status = 7\n" }), '', 'check: esp que no es solo MAP, no se mira el valor'); }
{ my %m = %$m1; $m{tag}='001|003'; $m{items}='a|b';
  like(chk(\%m, { values=>[1,2] }), qr/su salida no trae <003>/, 'check rojo: una metrica de varias etiquetas, falta una'); }

#=== shown_params ==================================================================
is(CNMControl::PluginTest::shown_params($m1->{params}, '10.0.0.1'), '-n 10.0.0.1 -p 80 -t 2 -k ****', 'shown_params: la IP del dispositivo; un secreto, nunca');
is(CNMControl::PluginTest::shown_params('tcp-check,[-n;IP;;2]:[-p;Puerto;80;0]', '10.0.0.1'), '-n 10.0.0.1 -p 80', 'shown_params: de un myrange');

#=== run_xagent con un Crawler::Xagent falso ======================================
{
	package FakeX;
	sub new { my ($c,%a)=@_; return bless { %a, runs=>[], st=>'', se=>'', ex=>0, en=>0, es=>'[OK]' }, $c; }
	sub fxm { return $_[0]; } sub subtype { $_[0]{sub}=$_[1]; }
	sub task_id { $_[0]{tid}=$_[1]; }
	sub stdout { $_[0]{st}=$_[1] if (@_>1); return $_[0]{st}; }
	sub stderr { $_[0]{se}=$_[1] if (@_>1); return $_[0]{se}; }
	sub exit_code { $_[0]{ex}=$_[1] if (@_>1); return $_[0]{ex}; }
	sub err_num { return $_[0]{en}; } sub err_str { return $_[0]{es}; }
	# As core_xagent_get: the script runs once by parameters; the second one comes from its cache
	sub modules_supported { my ($s,$d)=@_; $s->{en}=0; $s->{es}='[OK]';
		if (! $s->{seen}{$d->{md5par}}++) { push @{$s->{runs}}, $d->{subtype}; $s->{st} = $s->{out}{$d->{md5par}}; $s->{en} = $s->{err}{$d->{md5par}} || 0; $s->{es} = $s->{en} ? 'fallo' : '[OK]'; }
		return (['ALL'], $s->{val}{$d->{subtype}}, ['ev']); }
}
($ds) = CNMControl::PluginTest::descs($D, [], [], '10.0.0.1');
my $x = FakeX->new(out=>{ $ds->[0]{md5par}=>"<001> L = 0.1\n<002> S = 1\n", $ds->[2]{md5par}=>"<001> L = 0.2\n<002> S = 3\n" },
						 err=>{ $ds->[2]{md5par}=>100 }, val=>{ xagt_004010=>['0.1'], xagt_004011=>[1,0,0], xagt_004012=>['0.2'] });
my $res = CNMControl::PluginTest::run_xagent($x, $ds);
is_deeply([ map { $_->{desc}{subtype} } @$res ], ['xagt_004010','xagt_004011','xagt_004012'], 'run_xagent: los resultados en el orden del descriptor');
is(scalar(@{$x->{runs}}), 2, 'run_xagent: el script se ejecuta una vez por parametros');
is($res->[1]{stdout}, "<001> L = 0.1\n<002> S = 1\n", 'run_xagent: la metrica que sale de la cache lleva la salida del script de sus parametros');
is_deeply($res->[1]{values}, [1,0,0], 'run_xagent: y sus valores');
is($res->[2]{err_num}, 100, 'run_xagent: el error del script, en las metricas de sus parametros');
is($res->[0]{err_num}, 0, 'run_xagent: y no en las otras');
is(join(' | ', @{ CNMControl::PluginTest::check_metric($res->[2]{desc}, $res->[2]) }), 'el script da error (fallo)', 'run_xagent + check: el error sale como problema');
{ my $y = FakeX->new(out=>$x->{out}, err=>{}, val=>$x->{val});
  my $r2 = CNMControl::PluginTest::run_xagent($y, [ $ds->[0], $ds->[2], $ds->[1] ]);
  is_deeply([ map { $_->{desc}{subtype} } @$r2 ], ['xagt_004010','xagt_004012','xagt_004011'], 'run_xagent: el orden de entrada, aunque se agrupe por parametros'); }

#=== protect: las claves del dispositivo y del proxy, al log_secret =================
{
	package FakeP;
	sub new { my ($c,%a)=@_; return bless { %a, sec=>[] }, $c; }
	sub store { return $_[0]; } sub dbh { return 'DBH'; }
	sub get_device_credentials { my ($s,$dbh,$d)=@_; $s->{asked}=$d->{ip}; return $s->{cred}; }
	sub proxies { return $_[0]{prox}; }
	sub log_secret { my ($s,@v)=@_; my @x = grep { defined($_) && $_ ne '' } @v; push @{$s->{sec}}, @x; return scalar(@x); }
}
{ my $p = FakeP->new(cred=>{ '10.0.0.1'=>{ '$sec.wmi.user'=>'usuario', '$sec.wmi.pwd'=>'clave1', '$sec.wmi.port'=>'', '$sec.ssh.pwd'=>'clave2' } },
						prox=>{ 1=>{ proxy_pwd=>'pp', proxy_passphrase=>'' }, 2=>{ proxy_pwd=>'', proxy_passphrase=>'frase' } });
  my $n = CNMControl::PluginTest::protect($p, '10.0.0.1');
  is($p->{asked}, '10.0.0.1', 'protect: pide las credenciales del dispositivo por su IP');
  is_deeply([ sort @{$p->{sec}} ], [ sort qw(clave1 clave2 pp frase) ], 'protect: las claves (pwd) del dispositivo y las del proxy, no el usuario ni el puerto');
  is($n, 4, 'protect: cuantas'); }
{ my $p = FakeP->new(cred=>{}, prox=>{});
  is(CNMControl::PluginTest::protect($p, '10.0.0.9'), 0, 'protect: sin credenciales ni proxies, ninguna'); }

#=== el comando, hasta la base de datos ===========================================
SKIP: {
	my $cc = "$FindBin::Bin/../bin/cnm-control";
	my $libok = (-f '/opt/crawler/bin/SupportDir.pm') || grep { -f "$_/SupportDir.pm" } split(/:/, $ENV{PERL5LIB} || '');
	skip('sin /opt/crawler/bin (SupportDir.pm): el comando no arranca', 9) if (! $libok);
	my $tmp = tempdir(CLEANUP=>1);
	my $pd = "$tmp/tcp-check"; make_path("$pd/xagent/base");
	open(my $fh, '>', "$pd/linux_metric_tcp_check.json") or die; print $fh CNMControl::Plugin::descriptor_json($D); close($fh);
	sub run { my $out = `$_[0] 2>&1`; return ($? >> 8, $out); }
	my ($rc,$out) = run("$cc plugin test $pd");
	is($rc, 2, 'plugin test sin --device: rc 2'); like($out, qr/falta --device/, 'y lo dice');
	($rc,$out) = run("$cc plugin build $pd --metric xagt_004010");
	is($rc, 2, '--metric con build: rc 2');
	($rc,$out) = run("$cc plugin test $pd --device 10.0.0.1");
	is($rc, 1, 'sin el script en xagent/base: rc 1'); like($out, qr/no existe .*xagent\/base\/linux_metric_tcp_check\.pl/, 'y lo dice');
	open($fh, '>', "$pd/xagent/base/$SN") or die; print $fh "#!/usr/bin/perl\n"; close($fh); chmod(0644, "$pd/xagent/base/$SN");
	($rc,$out) = run("$cc plugin test $pd --device 10.0.0.1");
	is($rc, 1, 'el script no es ejecutable: rc 1'); like($out, qr/no es ejecutable/, 'y lo dice');
	chmod(0755, "$pd/xagent/base/$SN");
	($rc,$out) = run("$cc plugin test $pd --device 10.0.0.1 --set -x=1");
	is($rc, 1, '--set de un parametro que no existe: rc 1 (antes de ir a la base)'); like($out, qr/--set -x: el script no tiene ese parametro/, 'y lo dice');
}

#=== Phase 1 of the assistant: the _check of a family that asks for its candidates ($cnm.candidatas)
{
	package FakeXC; sub new { bless { runs=>[] }, shift } sub store { $_[0] } sub dbh { 1 }
	sub get_device_credentials { return {} }
	sub exec_vector { $_[0]{ev}=$_[1] } sub err_num { 0 } sub err_str { '' }
	sub _compose_params { my ($s,$p,$ip)=@_; my @o=(); while ($p =~ /\[(.*?);(.*?);(.*?);(.*?)\]/g) { push @o, "$1 ".(($4 eq '2') ? $ip : $3); } return join(' ',@o); }
	our @OUT=('1');
	sub execScript { my $s=shift; my $c=''; if ($s->{ev}{params} =~ /-l (\S+)/) { $s->{path}=$1; if (open(my $h,'<',$1)) { local $/; $c=<$h>; close($h); } } push @{$s->{runs}}, { params=>$s->{ev}{params}, cands=>$c }; return [ @OUT ]; }
	package main;
	my $cd = tempdir(CLEANUP=>1);
	open(my $h,'>',"$cd/svc-check") or die; print $h "#\n"; close($h);
	my $x = FakeXC->new();
	@FakeXC::OUT = ('1', 'xagt_1');
	my $c = CNMControl::PluginTest::run_check($x, 'svc-check,[-n;IP;;2]:[-l;Candidatas;$cnm.candidatas;0]', '10.0.0.1', $cd,
		[ { subtype=>'xagt_1', params=>'[-n;IP;;2]:[-k;Clave;$sec.x.pwd;1]:[-f;Filtro;A;0]' }, { subtype=>'xagt_2', params=>'[-f;Filtro;B;0]' } ]);
	is($x->{runs}[0]{cands}, "xagt_1\t-f=A\nxagt_2\t-f=B\n", 'run_check: el _check de una familia apuntada recibe las candidatas, sin la IP ni las credenciales');
	is_deeply([ $c->{value}, $c->{found} ], [ '1', { xagt_1=>1 } ], 'run_check: la puerta y las candidatas que aplican');
	ok(! -e $x->{path}, 'run_check: el fichero de candidatas se borra');
	$x = FakeXC->new(); @FakeXC::OUT = ('1');
	$c = CNMControl::PluginTest::run_check($x, 'svc-check,[-n;IP;;2]', '10.0.0.1', $cd, [ { subtype=>'xagt_1', params=>'' } ]);
	is_deeply([ $x->{runs}[0]{params}, $c->{found} ], [ '-n 10.0.0.1', undef ], 'run_check: una familia que no se apunta, como siempre');
}

#=== check_report: what plugin test says of each _check (cnm-control 0.48) ==================
{ my $R = sub { my ($l,$b) = CNMControl::PluginTest::check_report($_[0]); return [ $b, @$l ]; };
  is_deeply($R->({ skipped=>'no existe /x' }), [ 0, 'NO SE PRUEBA  no existe /x' ], 'check_report: saltado, sin problema');
  is_deeply($R->({ value=>'1', err_num=>0, first=>'1' }), [ 0, 'script:     sin error', 'da 1: el asistente asignaria estas metricas al dispositivo' ],
	'check_report: una familia que no pide candidatas y da un numero: sin problema');
  is_deeply($R->({ value=>'0', err_num=>0, first=>'0' }), [ 0, 'script:     sin error', 'da 0: el asistente no asignaria estas metricas al dispositivo' ], 'check_report: da 0');
  is_deeply($R->({ value=>'1', err_num=>0, first=>'1', found=>{ xagt_b=>1, xagt_a=>1 } }),
	[ 0, 'script:     sin error', 'da 1: el asistente asignaria estas metricas al dispositivo', 'candidatas que aplican al dispositivo: xagt_a, xagt_b' ], 'check_report: las candidatas que aplican, ordenadas');
  is_deeply($R->({ value=>'1', err_num=>0, first=>'1', found=>{} })->[-1], 'candidatas que aplican al dispositivo: ninguna', 'check_report: ninguna');
  is_deeply($R->({ err_num=>0, first=>'hola', found=>{} }), [ 1, 'script:     sin error', 'PROBLEMA    su primera linea no es un numero (hola)' ],
	'check_report: una familia que pide candidatas y no da un numero: problema, sin candidatas');
  is_deeply($R->({ err_num=>100, err_str=>'sin conectividad' }), [ 1, 'script:     error 100: sin conectividad', 'PROBLEMA    su primera linea no es un numero (no da salida)' ],
	'check_report: sin salida: el error y el problema'); }

done_testing();
