#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# XAGENT_log_secrets.t - The passwords of the credentials and of the proxies never reach the log
#	of the crawler, and the command of the script does not change (cnm-docs, REG-CNM-Seguridad
#	4.181, with the criterion of its section 4: cover the text of the log, not change how the
#	password travels).
#
#	Self-contained: no database (sqlSelectAll is replaced by the rows of the test) and no
#	crawler. It runs the real Crawler::Store (get_device_credentials, get_proxy_list), the real
#	Crawler::Xagent (_compose_params, execScript, with sudo as the crawler) and the real
#	Crawler::log, in stdout mode so that the test can read it:
#	1. get_device_credentials registers the passwords: no line writes them, at any level;
#	2. _compose_params gives the parameters of before, and execScript runs them: the script gets
#	   the passwords as before, and SCRIPT_START (info) and the rest of the lines cover them;
#	3. the error of credentials and the timeout of a script cover them in the text of the event;
#	4. the password of a proxy does not reach the log (execScript, and the dumps of proxy_list).
#
#	cd /opt/crawler/bin && perl t/XAGENT_log_secrets.t		(as root: execScript runs sudo)
#-------------------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use Data::Dumper;
use Crawler::Store;
use Crawler::Xagent;

my $tmp=tempdir(CLEANUP=>1);
chmod 0755, $tmp;
# The fake script writes each argument it gets on its own line
my $FAKE="$tmp/fake.sh";
{ open(my $h,'>',$FAKE) or die; print $h "#!/bin/sh\n: > $tmp/argv\nfor a in \"\$@\"; do printf '%s\\n' \"\$a\" >> $tmp/argv; done\necho '<001> Valor = 7'\nexit 0\n"; close($h); chmod 0755, $FAKE; }
my $SLOW="$tmp/lento.sh";
{ open(my $h,'>',$SLOW) or die; print $h "#!/bin/sh\nsleep 20\n"; close($h); chmod 0755, $SLOW; }
sub slurp { my $f=shift; open(my $h,'<',$f) or return ''; local $/; my $c=<$h>; close($h); return defined $c ? $c : ''; }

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

# The rows of the database for the test
our $ROWS=[];
{ no warnings qw(redefine once);
  *Crawler::Store::sqlSelectAll = sub { $libSQL::err=0; $libSQL::errstr=''; $libSQL::cmd='SELECT (prueba)'; return $ROWS; };
}

# Passwords as they are stored: one written for the shell (\$...) and one with " and a space
my $P1='\\$Xclave4v7';
my $P2='a"b c-9xq';
my $P3="q'r-7mm";		# with ' (Data::Dumper escapes it): only in the dump of the credentials
my $PX="Pr0xy'k\\9z";		# a proxy password with ' and \ (Data::Dumper escapes them)
my @FRAG=('Xclave4v7','c-9xq','r-7mm','Pr0xy');	# none of these may appear in any line
sub limpio { my @l=@_; my @m=grep { my $x=$_; grep { index($x,$_)>=0 } @FRAG } @l; return scalar(@m); }

my $store=Crawler::Store->new('log_level'=>'debug'); $store->log_mode(2);
my $x=Crawler::Xagent->new('cfg'=>{}, 'log_level'=>'debug'); $x->log_mode(2);
$x->store($store);

#-------------------------------------------------------------------------------------------
# 1. get_device_credentials registers the passwords
#-------------------------------------------------------------------------------------------
Crawler::_log_secrets_clear();
$ROWS=[ [1,'192.0.2.10','mssql','usr1',$P1,1433], [1,'192.0.2.10','ssh','usr2',$P2,22], [1,'192.0.2.10','wmi','usr3',$P3,135] ];
my $cred;
my @l=capture(sub { $cred=$store->get_device_credentials('dbh',{'ip'=>'192.0.2.10'}); });
is($cred->{'192.0.2.10'}->{'$sec.mssql.pwd'}, $P1, 'credenciales: el valor que devuelve no cambia');
@l=capture(sub { foreach my $lv (qw(debug info warning)) { $x->log($lv,"nivel $lv: $P1, $P2 y $P3"); } });
is(scalar(@l), 3, 'credenciales: una linea por nivel');
is(limpio(@l), 0, 'credenciales: ninguna clave sale en el log, en ningun nivel');

#-------------------------------------------------------------------------------------------
# 2. _compose_params and execScript: the command of before, the log covered
#-------------------------------------------------------------------------------------------
my $dbparams='[-host;Host;;2]:[-user;Usuario;$sec.mssql.user;0]:[-pwd;Clave;$sec.mssql.pwd;0]:[-p2;Clave2;$sec.ssh.pwd;0]';
my $params;
my @lc=capture(sub { $params=$x->_compose_params($dbparams,'192.0.2.10',$cred); });
# as it was composed before 4.181: a value with \ or a space goes between " with its " escaped
is($params, '-host 192.0.2.10 -user usr1 -pwd "\\$Xclave4v7" -p2 "a\\"b c-9xq"', 'parametros: los de antes, byte a byte');
is(limpio(@lc), 0, 'parametros: ni las claves ni su volcado salen en el log (debug)');

my $ev={ 'file_script'=>$FAKE, 'params'=>$params, 'proxy_type'=>'linux', 'proxy_user'=>'root', 'proxy_pwd'=>$PX,
         'proxy_passphrase'=>'', 'proxy_host'=>'localhost', 'proxy_port'=>22, 'task_id'=>'t-4181', 'host_ip'=>'192.0.2.10', 'timeout'=>20 };
$x->exec_vector($ev);
unlink "$tmp/argv";
my $out;
@l=capture(sub { $out=$x->execScript(); });
my $want=do { system("/bin/sh","-c","$FAKE $params >/dev/null"); slurp("$tmp/argv") };	# the same command, through the shell
unlink "$tmp/argv"; @l=(@l, capture(sub { $out=$x->execScript(); }));
my $got=slurp("$tmp/argv");
is($got, "-host\n192.0.2.10\n-user\nusr1\n-pwd\n\$Xclave4v7\n-p2\na\"b c-9xq\n", 'script: recibe las claves como antes');
is($got, $want, 'script: execScript lanza la orden de los parametros, sin cambios');
is_deeply($out, ['<001> Valor = 7'], 'script: su respuesta llega igual');
ok(scalar(grep { /SCRIPT_START .* -pwd \*\*\*\* -p2 \*\*\*\*/ } @l) > 0, 'log: SCRIPT_START con las claves tapadas');
ok(scalar(grep { /SCRIPT_START .* -user usr1 / } @l) > 0, 'log: el usuario sigue visible');
is(limpio(@l), 0, 'log: ninguna clave en ninguna linea de execScript (debug)');

#-------------------------------------------------------------------------------------------
# 3. The text of the event: error of credentials and timeout
#-------------------------------------------------------------------------------------------
$ev->{'params'}='-pwd "\\$Xclave4v7" -otra $sec.ldap.pwd';
$x->exec_vector($ev);
@l=capture(sub { $x->execScript(); });
like($x->stderr(), qr/ERROR DE CREDENCIALES.*\$sec\.ldap\.pwd/, 'evento: el error de credenciales sigue diciendo cual falta');
is(limpio($x->stderr()), 0, 'evento: el error de credenciales no lleva la clave');
is(limpio(@l), 0, 'evento: tampoco el log');

$ev->{'file_script'}=$SLOW; $ev->{'params'}=$params; $ev->{'timeout'}=6;
$x->exec_vector($ev);
@l=capture(sub { $x->execScript(); });
like($x->stderr(), qr/TIMEOUT AL EJECUTAR SCRIPT/, 'evento: el script lento da timeout');
is(limpio($x->stderr()), 0, 'evento: el texto del timeout no lleva la clave');
is(limpio(@l), 0, 'evento: tampoco el log del timeout');

#-------------------------------------------------------------------------------------------
# 4. The password of a proxy
#-------------------------------------------------------------------------------------------
Crawler::_log_secrets_clear();
$ev={ 'file_script'=>$FAKE, 'params'=>'-n 1', 'proxy_type'=>'otro', 'proxy_user'=>'cnm', 'proxy_pwd'=>$PX,
      'proxy_host'=>'192.0.2.99', 'task_id'=>'t-proxy', 'host_ip'=>'192.0.2.10', 'timeout'=>20 };
$x->exec_vector($ev);
@l=capture(sub { $x->execScript(); $x->log('info',"conex ($ev->{proxy_user}|$ev->{proxy_pwd})"); });
is(limpio(@l), 0, 'proxy: execScript registra su clave');

Crawler::_log_secrets_clear();
$ROWS=[ [3,'192.0.2.99',22,'linux','cnm',$PX,'',undef,undef,undef] ];
my $p;
@l=capture(sub { $p=$store->get_proxy_list('dbh'); my $d=Dumper($p); $d =~ s/\n/ /g; $x->log('info',"proxies=$d"); });
is($p->{3}->{'proxy_pwd'}, $PX, 'proxy_list: el valor que devuelve no cambia');
ok(scalar(grep { /proxies=/ } @l) > 0, 'proxy_list: el volcado se escribe');
is(limpio(@l), 0, 'proxy_list: su clave no sale en el volcado (con la \' y la \\ que pone Dumper)');

done_testing();
