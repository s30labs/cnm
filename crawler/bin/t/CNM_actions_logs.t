#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# CNM_actions_logs.t - What actionsd writes to the log (PROY-CNM-Syslog-Motor-Plan, phase 1)
#
#	Self-contained: it does not need the database, actionsd or cnm-testbed. It runs the real
#	Crawler::log (in stdout mode, so that the test can read it) and the real code of
#	Crawler::Actions that writes the lines:
#	1. the registry of secrets of Crawler::log: a registered value never reaches the log;
#	2. _start_external_cmd with a device credential and a proxy password: they reach
#	   neither the lines of Actions nor the CMD that Xagent logs (here, a fake Xagent that
#	   logs like the real one), at any level; and the trace TERMINADA with rc, duration and
#	   size of the output, while the detail (CMD, data, DB) stays in debug;
#	3. log_pull: the password of the device does not reach the dump of the rows, and there
#	   is one line per file at info;
#	4. _end_action: TERMINADA at info if rc 0 and at warning otherwise.
#
#	cd /opt/crawler/bin && perl t/CNM_actions_logs.t
#-------------------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);

#-------------------------------------------------------------------------------------------
# Fakes: the store (no database) and Xagent (it logs the CMD as Xagent::execScript does)
#-------------------------------------------------------------------------------------------
package FakeDBH;
sub new { bless {}, shift }

package FakeStore;
our ($CRED,$D2L)=({},[]);
sub new { bless {}, shift }
sub get_device_credentials { my %c=map { $_=>{ %{$CRED->{$_}} } } keys %$CRED; return \%c; }	# a copy, as the real one
sub get_device2log { return $D2L; }
sub script2file { return 1; }
sub open_db { return FakeDBH->new(); }
sub close_db { return 1; }
sub update_db { return 1; }
sub set_device2log { return 1; }
sub set_log_pull_lines { return 1; }
sub rotate_log_pull_lines { return 1; }
sub get_cfg_syslog_remote_alerts { return {}; }
sub error { return 0; }
sub errorstr { return ''; }
sub lastcmd { return ''; }
sub AUTOLOAD { our $AUTOLOAD; return if ($AUTOLOAD =~ /DESTROY$/); return []; }

package FakeXagent;
use Crawler;
our @ISA=qw(Crawler);
our $OUT=['salida de prueba','linea 2'];
sub script_dir { return $FakeXagent::DIR; }
sub proxies { return {}; }
sub get_proxy_credentials { my ($s)=@_; $s->{_ev}{'proxy_pwd'}=$FakeXagent::PROXY_PWD; $s->{_ev}{'proxy_user'}='cnm'; $s->{_ev}{'proxy_host'}='localhost'; return; }
sub exec_vector { my ($s,$v)=@_; if (defined $v) { $s->{_ev}=$v; } return $s->{_ev}; }
our $LOG_RESPONSE;
sub execScript {
	my ($s)=@_; my $ev=$s->{_ev};
	$LOG_RESPONSE=$ev->{'log_response'};
	# as Xagent::execScript (SCRIPT_START with the CMD, and the error of the proxy with its password)
	$s->log('info',"execScript [$ev->{proxy_host}]:: SCRIPT_START CMD=/usr/bin/sudo -E -u $ev->{proxy_user}  $ev->{file_script} $ev->{params}");
	$s->log('info',"execScript [$ev->{proxy_host}]:: [ERROR] EN conex ($ev->{proxy_user}|$ev->{proxy_pwd})");
	return $OUT;
}

package main;
use Crawler::Actions;
use Crawler::Xagent;

my $tmp=tempdir(CLEANUP=>1);
$FakeXagent::DIR=$tmp;
open(my $fs,'>',"$tmp/prueba.pl"); print $fs "#!/bin/sh\n"; close($fs);

my $PWD='S3cr3t-pwd';			# device password (credentials.pwd)
my $PROXY_PWD='Pr0xy-Secret';	# proxy password (xagent)
my $LOGPWD='L0gPull-Pwd';		# password of a log_pull device
$FakeXagent::PROXY_PWD=$PROXY_PWD;

my $N=0;
# capture(\&code): what Crawler::log prints to stdout while code runs
sub capture {
	my ($code)=@_;
	my $f="$tmp/log.".(++$N);
	open(my $old,'>&',\*STDOUT) or die; open(STDOUT,'>',$f) or die; select((select(STDOUT),$|=1)[0]);
	eval { $code->(); }; my $e=$@;
	close(STDOUT); open(STDOUT,'>&',$old) or die;
	die $e if ($e);
	open(my $fh,'<',$f) or die; my @l=<$fh>; close($fh); chomp(@l);
	return @l;
}
sub mk {	# an Actions, Xagent and store, with the log in stdout at $level
	my ($level)=@_;
	my $a=Crawler::Actions->new('cfg'=>{}, 'log_level'=>$level, 'role'=>'cmd');
	$a->log_mode(2);
	my $x=FakeXagent->new('cfg'=>{}, 'log_level'=>$level); $x->log_mode(2); $x->exec_vector({});
	$a->xagent($x);
	$a->store(FakeStore->new());
	return $a;
}
{ no warnings qw(redefine once);
  *Crawler::Actions::dispath_notifications = sub { return ''; };	# not under test: it sends
}

#-------------------------------------------------------------------------------------------
# 1. The registry of secrets in Crawler::log
#-------------------------------------------------------------------------------------------
Crawler::_log_secrets_clear();
my $a=mk('debug');
my @l=capture(sub { $a->log('info',"sin secretos: pwd=$PWD"); });
like($l[0], qr/pwd=\Q$PWD\E \(/, 'registro: sin nada registrado, la linea no cambia');
is($a->log_secret($PWD,undef,'',$PWD), 1, 'registro: undef y vacio no se registran, ni dos veces el mismo');
@l=capture(sub { foreach my $lv (qw(debug info notice warning)) { $a->log($lv,"nivel $lv: -pwd=$PWD y '$PWD'"); } });
is(scalar(@l), 4, 'registro: una linea por nivel');
is(scalar(grep { /\Q$PWD\E/ } @l), 0, 'registro: el valor no sale en ningun nivel');
is(scalar(grep { /-pwd=\*\*\*\* y '\*\*\*\*'/ } @l), 4, 'registro: en su lugar sale ****');
$a->log_secret('ab1','S3cr3t');	# a short one, and one inside $PWD
@l=capture(sub { $a->log('info',"corto: -p ab1 y xab1y, largo: $PWD"); });
like($l[0], qr/-p \*\*\*\* y xab1y/, 'registro: un valor corto, solo como palabra entera');
like($l[0], qr/largo: \*\*\*\* \(/, 'registro: el mas largo primero (no queda medio valor a la vista)');
@l=capture(sub { $a->log('info',"porcentaje 100% $PWD"); });
like($l[0], qr/porcentaje 100p \*\*\*\*/, 'registro: el resto del tratamiento de la linea sigue igual');

#-------------------------------------------------------------------------------------------
# 2. _start_external_cmd: credentials, trace and levels
#-------------------------------------------------------------------------------------------
$FakeStore::CRED={ '10.0.0.1'=>{ '$sec.ssh.user'=>'usuario1', '$sec.ssh.pwd'=>$PWD, '$sec.ssh.port'=>22 } };
my %dbdata=(action=>'app-x', format=>0, id_qactions=>77, id_proxy=>1, app_name=>'prueba', name=>'abcd1234', task=>'app-x');
$Crawler::Actions::TASK2IP{'app-x'}=['10.0.0.1'];
my $params='-h __TASK2DEVICE__ -u $sec.ssh.user -p $sec.ssh.pwd';

Crawler::_log_secrets_clear();
$a=mk('debug');
@l=capture(sub { $a->_start_external_cmd('prueba.pl',$params,\%dbdata,"$tmp/res-77",'app-x',undef); });
ok(scalar(@l) > 3, 'externa (debug): hay lineas ('.scalar(@l).')');
is(scalar(grep { /\Q$PWD\E/ } @l), 0, 'externa (debug): la clave del dispositivo no sale');
is(scalar(grep { /\Q$PROXY_PWD\E/ } @l), 0, 'externa (debug): la clave del proxy no sale');
ok(grep({ /SCRIPT_START CMD=.* -u usuario1 -p '\*\*\*\*'/ } @l), 'externa (debug): el CMD de Xagent sale, con la clave tapada y el usuario visible');
ok(grep({ /\(cnm\|\*\*\*\*\)/ } @l), 'externa (debug): la clave del proxy, tapada');
my ($term)=grep { /TERMINADA/ } @l;
like($term // '', qr/TERMINADA ID=77 TASK=app-x rc=0 dur=\d+\.\ds salida=24 rcstr=APLICACION: prueba/, 'externa: TERMINADA con rc, duracion y bytes de salida');

Crawler::_log_secrets_clear();
$a=mk('info');
@l=capture(sub { $a->_start_external_cmd('prueba.pl',$params,\%dbdata,"$tmp/res-77",'app-x',undef); });
is(scalar(grep { /\Q$PWD\E|\Q$PROXY_PWD\E/ } @l), 0, 'externa (info): ninguna clave');
is(scalar(grep { /EXEC APP RAW|data=|RECONNECT|CLOSE DB|cmd=UPDATE|DBH=/ } @l), 0, 'externa (info): ni CMD de Actions, ni la salida, ni la BD');
is(scalar(grep { /TERMINADA ID=77/ } @l), 1, 'externa (info): TERMINADA, una vez');
is(scalar(grep { /^_start_external_cmd::|^_end_action::/ } @l), 1, 'externa (info): de Actions, solo TERMINADA ('.join(' | ',grep { /^_start_external_cmd::|^_end_action::/ } @l).')');

# The context of the child of an action: every line of the process carries it, Xagent's too
Crawler::_log_secrets_clear();
$a=mk('info');
@l=capture(sub {
	my $prev=$a->log_context('A:abcd1234');
	$a->_start_external_cmd('prueba.pl',$params,\%dbdata,"$tmp/res-77",'app-x',undef);
	$a->log_context($prev);
	$a->log('info','despues del contexto');
});
my @ctx=grep { !/despues del contexto/ } @l;
ok(scalar(@ctx) >= 3, 'contexto: hay lineas de Actions y de Xagent ('.scalar(@ctx).')');
is(scalar(grep { !/^\[A:abcd1234\] / } @ctx), 0, 'contexto: todas empiezan por [A:abcd1234], las de Xagent tambien');
ok(grep({ /^\[A:abcd1234\] execScript .*SCRIPT_START/ } @ctx), 'contexto: SCRIPT_START de Xagent, con la etiqueta');
ok(grep({ /^despues del contexto/ } @l), 'contexto: al quitarlo, la linea vuelve a salir sin etiqueta');

# The response of an application: Actions asks Xagent for the size only (SCRIPT_END)
is($FakeXagent::LOG_RESPONSE, 'size', 'externa: Actions pide a Xagent solo el tamano de la respuesta (log_response=size)');
my ($ei,$ed)=Crawler::Xagent::_script_end_msg('localhost','T1',"salida de prueba\nlinea 2\n",'size');
is($ei, 'execScript [localhost]:: SCRIPT_END T1 RESPONSE=25 bytes 2 lineas', 'SCRIPT_END (size): en info, bytes y lineas, sin el contenido');
is($ed, 'execScript [localhost]:: SCRIPT_END T1 RESPONSE=salida de prueba.linea 2.', 'SCRIPT_END (size): el contenido, en la linea de debug');
($ei,$ed)=Crawler::Xagent::_script_end_msg('localhost','T1',"[1] a INRANGE=0\n[2] b INRANGE=1",undef);
is($ei, 'execScript [localhost]:: SCRIPT_END T1 RESPONSE=[1] a INRANGE=0.[2] b INRANGE=1', 'SCRIPT_END (metricas, por defecto): entero en info, como siempre');
ok(! defined $ed, 'SCRIPT_END (por defecto): sin linea de debug');
($ei,$ed)=Crawler::Xagent::_script_end_msg('localhost','T1','','size');
is($ei, 'execScript [localhost]:: SCRIPT_END T1 RESPONSE=0 bytes 0 lineas', 'SCRIPT_END (size): respuesta vacia');

#-------------------------------------------------------------------------------------------
# 3. log_pull: the dump of the rows and one line per file
#-------------------------------------------------------------------------------------------
#	d.id_dev,d.ip,name,domain,critic,logfile,todb,script,last_access,last_line,parser,c.name,c.type,c.user,c.pwd,c.port,tabname
$FakeStore::D2L=[ [5,'10.0.0.2','equipo','dom',0,'/var/log/x',0,'',0,0,'p1','cred1','ninguno','usuario2',$LOGPWD,22,''] ];
Crawler::_log_secrets_clear();
$a=mk('debug');
@l=capture(sub { $a->log_pull(FakeDBH->new()); });
ok(grep({ /rres=/ } @l), 'log_pull (debug): sale el volcado de las filas');
is(scalar(grep { /\Q$LOGPWD\E/ } @l), 0, 'log_pull (debug): sin la clave, tampoco en el volcado');
Crawler::_log_secrets_clear();
$a=mk('info');
@l=capture(sub { $a->log_pull(FakeDBH->new()); });
my @lp=grep { /^(do_task|log_pull)::/ } @l;
is(scalar(@lp), 1, 'log_pull (info): una linea por fichero ('.join(' | ',@lp).')');
like($lp[0] // '', qr/^log_pull:: ninguno-10\.0\.0\.2-\/var\/log\/x OK lineas=0 nuevas=0 parser=p1 \(/, 'log_pull (info): con tipo, ip, fichero, estado y lineas');

#-------------------------------------------------------------------------------------------
# 4. _end_action: the level of TERMINADA
#-------------------------------------------------------------------------------------------
$a=mk('warning');
@l=capture(sub {
	$a->_end_action(undef,81,0,'bien',{'t0'=>[Time::HiRes::gettimeofday()],'name'=>'n81','task'=>'t'});
	$a->_end_action(undef,82,1,"mal\ncon salto",{'t0'=>[Time::HiRes::gettimeofday()],'name'=>'n82','task'=>'t'});
	$a->_end_action(undef,83,0,'sin info');
});
is(scalar(grep { /TERMINADA ID=81/ } @l), 0, 'TERMINADA: con rc 0 es info (no sale en warning)');
ok(grep({ /TERMINADA ID=82 TASK=t rc=1 dur=\d+\.\ds salida=- rcstr=mal con salto \(/ } @l), 'TERMINADA: con rc distinto de 0 es warning, en una linea');
$a=mk('info');
@l=capture(sub { $a->_end_action(undef,83,0,'sin info'); });
ok(grep({ /TERMINADA ID=83 rc=0 dur=- salida=- rcstr=sin info/ } @l), 'TERMINADA: sin datos de la accion, con lo que hay');

#-------------------------------------------------------------------------------------------
# 4b. create_store (Crawler.pm): the password of the database does not reach the log
#-------------------------------------------------------------------------------------------
Crawler::_log_secrets_clear();
my $DBPWD='Db-Pwd-0038';
$a=Crawler::Actions->new('cfg'=>{'db_server'=>['localhost'],'db_name'=>['onm'],'db_user'=>['onm'],'db_pwd'=>[$DBPWD],'host_name'=>['h']}, 'log_level'=>'debug', 'role'=>'cmd');
$a->log_mode(2);
@l=capture(sub { $a->create_store(); });
ok(grep({ /^create_store:: hidx db_server=localhost db_name=onm db_user=onm \(/ } @l), 'create_store: la linea sale, con servidor, base y usuario ('.join(' | ',@l).')');
is(scalar(grep { /\Q$DBPWD\E|db_pwd=/ } @l), 0, 'create_store: sin la clave de la base de datos');

#-------------------------------------------------------------------------------------------
# 4c. ENCOLADA: MODO from atype, TAREA only for the tasks that stay, ATYPE with its name
#-------------------------------------------------------------------------------------------
my $enc=sub { my ($at,$exec,$owned)=@_; return Crawler::Actions::_encolada_msg(
	{'id_cfg_task_configured'=>31,'name'=>'COPIAR BACKUP','exec'=>$exec},
	{'name'=>'28721d32','task'=>'app-backup','atype'=>$at,'auser'=>'admin'}, $owned); };
is($enc->(11,1,0), '[A:28721d32] task2action:: ENCOLADA MODO=CONSOLA USER=admin TASK=app-backup ATYPE=11(APP_DEFERRED)', 'ENCOLADA: 11, de consola, sin TAREA');
is($enc->(10,1,0), '[A:28721d32] task2action:: ENCOLADA MODO=CONSOLA USER=admin TASK=app-backup ATYPE=10(APP_IP_DEFERRED)', 'ENCOLADA: 10, de consola');
is($enc->(0,1,1), "[A:28721d32] task2action:: ENCOLADA MODO=CONSOLA USER=admin TASK=app-backup ATYPE=0(APP_IP_ONLINE) (la lanza este proceso, PID=$$)", 'ENCOLADA: 0, de consola, la propia con el PID');
is($enc->(12,0,0), '[A:28721d32] task2action:: ENCOLADA MODO=PROGRAMADA TAREA=31:"COPIAR BACKUP" USER=admin TASK=app-backup ATYPE=12(TASK_SCHEDULED)', 'ENCOLADA: 12 sin exec, PROGRAMADA con TAREA');
is($enc->(12,1,0), '[A:28721d32] task2action:: ENCOLADA MODO=AHORA TAREA=31:"COPIAR BACKUP" USER=admin TASK=app-backup ATYPE=12(TASK_SCHEDULED)', 'ENCOLADA: 12 con exec, AHORA');
is($enc->(13,0,0), '[A:28721d32] task2action:: ENCOLADA MODO=EVENTO TAREA=31:"COPIAR BACKUP" USER=admin TASK=app-backup ATYPE=13(TASK_EVENT)', 'ENCOLADA: 13, EVENTO');
is(Crawler::Actions::_encolada_msg({'id_cfg_task_configured'=>8,'name'=>'arp','exec'=>1},{'name'=>'7d25f345','task'=>'app_mib2_arptable','atype'=>12,'auser'=>'admin'},0,'DESCARTADA SIN DISPOSITIVOS'),
	'[A:7d25f345] task2action:: DESCARTADA SIN DISPOSITIVOS MODO=AHORA TAREA=8:"arp" USER=admin TASK=app_mib2_arptable ATYPE=12(TASK_SCHEDULED)', 'DESCARTADA: mismos campos que ENCOLADA, con su verbo');
is($enc->(7,0,0), '[A:28721d32] task2action:: ENCOLADA MODO=? USER=admin TASK=app-backup ATYPE=7(?)', 'ENCOLADA: atype desconocido, sin inventar');

#-------------------------------------------------------------------------------------------
# 5. The WAIT line carries the volume of the cycle
#-------------------------------------------------------------------------------------------
$a=mk('info');
$a->lapse(60);
$a->time_ref(time()-3600);	# late: the WAIT line without sleeping
$a->{'_ciclo'}={'ENCOLADAS'=>4,'LANZADAS'=>3,'PERDIDAS'=>1};
@l=capture(sub { $a->idle_time(); });
ok(grep({ /\|WAIT=-\d+\|ENCOLADAS=4\|LANZADAS=3\|PERDIDAS=1\]/ } @l), 'WAIT: con ENCOLADAS, LANZADAS y PERDIDAS ('.join(' | ',@l).')');
$a->lapse(1); $a->time_ref(time());	# on time: the info line, sleeping at most 1 s
@l=capture(sub { $a->idle_time(); });
ok(grep({ /-W- actionsd\|WAIT=[01]\|ENCOLADAS=4\|LANZADAS=3\|PERDIDAS=1 \(/ } @l), 'WAIT (a tiempo): con los contadores ('.join(' | ',@l).')');
$a->lapse(60); $a->time_ref(time()-3600);
delete $a->{'_ciclo'};
@l=capture(sub { $a->idle_time(); });
ok(grep({ /\|WAIT=-\d+\|ENCOLADAS=0\|LANZADAS=0\|PERDIDAS=0\]/ } @l), 'WAIT: sin contadores, a 0');

done_testing();
