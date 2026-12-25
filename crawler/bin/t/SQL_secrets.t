#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba de CNMScripts::MSSQL y CNMScripts::MySQL (cnm-docs, REG-CNM-Seguridad 4.180): la clave de
# la base de datos no va en el log (syslog, /var/log/scripts.log): sale como -P *** (sqlcmd) o
# -p*** (mysql). Y la orden que se ejecuta es la de siempre, byte a byte: la clave sigue donde
# estaba, para que la reciba igual (el criterio de 4.114: se tapa el texto del log, no se cambia
# como viaja la clave). Ademas: check_remote de MSSQL solo da OK si SELECT @@VERSION contesta, y
# support/chk-credential arranca sin el SDK de vSphere.
# Sin red ni base de datos: la orden es un programa falso que apunta sus argumentos.
#
#   perl t/SQL_secrets.t      (desde /opt/crawler/bin)
#------------------------------------------------------------------------------
use lib "/opt/crawler/bin";
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use CNMScripts::MSSQL;
use CNMScripts::MySQL;

my $TMP = tempdir(CLEANUP=>1);
chdir $TMP or die;		# the glob of a password (p*q?r) must not find files
my $FAKE = "$TMP/fake";
# The fake command writes each argument it gets on its own line
{ open(my $h,'>',$FAKE) or die;
  print $h "#!/bin/sh\n: > $TMP/argv\nfor a in \"\$@\"; do printf '%s\\n' \"\$a\" >> $TMP/argv; done\nexit 0\n";
  close($h); chmod 0755, $FAKE; }
sub slurp { my $f=shift; open(my $h,'<',$f) or return ''; local $/; my $c=<$h>; close($h); return defined $c ? $c : ''; }
# The arguments that a command (one string, as system() runs it) gives to the fake command
sub argv_of { my $cmd=shift; unlink "$TMP/argv"; system($cmd); return slurp("$TMP/argv"); }

my @LOG = ();
{ no warnings 'redefine';
  *CNMScripts::log = sub { my ($self,$level,@m)=@_; push @LOG, join(' ',@m); };
  *CNMScripts::wait_for_docker = sub { }; }

# Passwords as the script gets them. The second one is what linux_metric_db_mssqlCmd.pl makes of a
# password that starts with $ (it adds \, line 83); the others, with characters the shell changes
my @PWD = ('Zq7-clave-de-prueba-9x', '\\$Xclave4v7', 'Ab\\\\cd9k', 'p*q?r7zz', 'c"o"m9xx');

foreach my $pwd (@PWD) {
	#=== MSSQL sqlcmd_run =================================================================
	{ my $s = CNMScripts::MSSQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.1', 'user'=>'u1', 'pwd'=>$pwd, 'db'=>'d1');
	  # the command as sqlcmd_run built it before 4.180 (56d7e16, CNMScripts/MSSQL.pm:248), with
	  # its database_option (' -d d1') and separator_option (" -s '|' ", without 'json')
	  my $old = $FAKE.' 192.0.2.1,1433 -U u1 -P '.$pwd.' '.' -d d1'.' '." -s '|' ".' -Q "'.'SET NOCOUNT ON;SELECT 1 AS a'.'"';
	  my $want = argv_of($old);
	  @LOG=(); unlink "$TMP/argv";
	  $s->sqlcmd_run('SELECT 1 AS a', {});
	  my $got = slurp("$TMP/argv");
	  ok($want ne '', "mssql [$pwd]: la orden de antes se ejecuta");
	  is($got, $want, "mssql [$pwd]: la orden que se ejecuta es la de antes, argumento a argumento");
	  ok(scalar(grep { /sqlcmd_run .* -P \*\*\* / } @LOG) > 0, "mssql [$pwd]: el log lleva -P ***");
	  is(scalar(grep { index($_,$pwd) >= 0 } @LOG), 0, "mssql [$pwd]: la clave no va en el log"); }

	#=== MySQL sqlcmd_run =================================================================
	{ my $s = CNMScripts::MySQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.2', 'user'=>'u2', 'pwd'=>$pwd, 'db'=>'d2');
	  # the command as sqlcmd_run built it before 4.180 (56d7e16, CNMScripts/MySQL.pm:217), with
	  # the port, that it passes since 0034 (-P, 3306 if none is given)
	  my $old = $FAKE.' -h 192.0.2.2 -P 3306 -u u2 -p'.$pwd.' '.'d2'.' -e "'.'SELECT 1'.'"';
	  my $want = argv_of($old);
	  @LOG=(); unlink "$TMP/argv";
	  $s->sqlcmd_run('SELECT 1');
	  my $got = slurp("$TMP/argv");
	  ok($want ne '', "mysql [$pwd]: la orden de antes se ejecuta");
	  is($got, $want, "mysql [$pwd]: la orden que se ejecuta es la de antes, argumento a argumento");
	  ok(scalar(grep { /sqlcmd_run >> .* -p\*\*\* / } @LOG) > 0, "mysql [$pwd]: el log lleva -p***");
	  is(scalar(grep { index($_,$pwd) >= 0 } @LOG), 0, "mysql [$pwd]: la clave no va en el log"); }
}

#=== MySQL: el puerto llega al cliente (-P), y uno que no es un numero no se pasa ===========
foreach my $c (['3307', "-P\n3307\n"], ['', ''], ['33x7', '']) {
	my $s = CNMScripts::MySQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.2', 'user'=>'u2', 'pwd'=>$PWD[0], 'db'=>'d2');
	$s->port($c->[0]) if ($c->[0] ne '');
	unlink "$TMP/argv"; @LOG=();
	$s->sqlcmd_run('SELECT 1');
	my $got = slurp("$TMP/argv");
	my $want = ($c->[0] eq '') ? "-P\n3306\n" : $c->[1];
	if ($want eq '') { unlike($got, qr/^-P$/m, "mysql: el puerto [$c->[0]] no se pasa (no es un numero)"); }
	else { like($got, qr/^-h\n192\.0\.2\.2\n\Q$want\E-u\n/, "mysql: el puerto [".($c->[0] eq '' ? 'por defecto' : $c->[0])."] llega como -P"); }
}

#=== Las lineas de error tambien la tapan ==================================================
{ my $F3 = "$TMP/fake3";
  open(my $h,'>',$F3) or die; print $h "#!/bin/sh\necho 'fallo de prueba' >&2\nexit 1\n"; close($h); chmod 0755, $F3;
  my $pwd = $PWD[0];
  my $s = CNMScripts::MSSQL->new('cmd'=>$F3, 'host'=>'192.0.2.1', 'user'=>'u1', 'pwd'=>$pwd);
  @LOG=(); $s->sqlcmd_run('SELECT 1', {});
  ok(scalar(grep { /\*\*ERROR\*\* .*cmdc=.* -P \*\*\* / } @LOG) > 0, 'mssql: la linea de error lleva la orden con -P ***');
  is(scalar(grep { index($_,$pwd) >= 0 } @LOG), 0, 'mssql: la clave no va en la linea de error');
  my $m = CNMScripts::MySQL->new('cmd'=>$F3, 'host'=>'192.0.2.2', 'user'=>'u2', 'pwd'=>$pwd);
  @LOG=(); $m->sqlcmd_run('SELECT 1');
  ok(scalar(grep { /\*\*ERROR\*\* .*cmdc=.* -p\*\*\* / } @LOG) > 0, 'mysql: la linea de error lleva la orden con -p***');
  is(scalar(grep { index($_,$pwd) >= 0 } @LOG), 0, 'mysql: la clave no va en la linea de error'); }

#=== MSSQL check_remote: solo vale si SELECT @@VERSION contesta ===========================
{ my $F2 = "$TMP/fake2";
  for my $c ([ '', 1, 'sin salida: no es una credencial valida' ], [ 'Microsoft SQL Server 2019 (RTM) - 15.0', 0, 'con la version: valida' ]) {
    open(my $h,'>',$F2) or die; print $h "#!/bin/sh\nprintf '%s' '$c->[0]'\nexit 0\n"; close($h); chmod 0755, $F2;
    my $s = CNMScripts::MSSQL->new('cmd'=>$F2, 'host'=>'192.0.2.1', 'user'=>'u1', 'pwd'=>$PWD[0]);
    $s->check_remote('192.0.2.1');
    is($s->err_num(), $c->[1], "mssql check_remote $c->[2]");
  } }

#=== support/chk-credential arranca sin el SDK de vSphere (VMware::*) ======================
{ open(my $h,'>',"$TMP/SinVMware.pm") or die;
  print $h "package SinVMware;\nunshift \@INC, sub { die \"Can't locate \$_[1] (sin el SDK de vSphere)\\n\" if \$_[1] =~ m{^VMware/}; return; };\n1;\n";
  close($h);
  # next to the test, or where it is installed (a copy of the test run from /tmp)
  my $f = "$FindBin::Bin/../support/chk-credential";
  $f = '/opt/crawler/bin/support/chk-credential' if (! -f $f);
  my $rc = system("perl -I$TMP -MSinVMware -c $f >$TMP/c.out 2>&1");
  is($rc, 0, 'chk-credential compila sin VMware::*') or diag(slurp("$TMP/c.out")); }

done_testing();
