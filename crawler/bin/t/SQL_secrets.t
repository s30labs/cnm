#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba de CNMScripts::MSSQL y CNMScripts::MySQL (cnm-docs, REG-CNM-Seguridad 4.180): la clave de
# la base de datos no va en la linea de ordenes (se ve con ps) ni en el log (va a syslog, a
# /var/log/scripts.log): va en SQLCMDPASSWORD (sqlcmd, pasada al contenedor con docker run -e) o en
# un fichero de opciones temporal (cliente mysql, --defaults-file). Y CNMScripts::MySQL pasa el
# puerto (-P).
# Sin red ni base de datos: la orden es un programa falso que apunta sus argumentos y su entorno.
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

my $PWD = 'Zq7-clave-de-prueba-9x';
my $TMP = tempdir(CLEANUP=>1);
my $FAKE = "$TMP/fake";
# The fake command records its arguments, SQLCMDPASSWORD, and a copy of the --defaults-file it gets
# (with its permissions), because the module removes that file after the command
{ open(my $h,'>',$FAKE) or die;
  print $h "#!/bin/sh\necho \"\$*\" > $TMP/argv\nprintf '%s' \"\$SQLCMDPASSWORD\" > $TMP/env\n";
  print $h "for a in \"\$@\"; do case \"\$a\" in --defaults-file=*) f=\${a#--defaults-file=}; cp \"\$f\" $TMP/defaults; stat -c %a \"\$f\" > $TMP/mode;; esac; done\nexit 0\n";
  close($h); chmod 0755, $FAKE; }
sub slurp { my $f=shift; open(my $h,'<',$f) or return ''; local $/; my $c=<$h>; close($h); return defined $c ? $c : ''; }

my @LOG = ();
{ no warnings 'redefine';
  *CNMScripts::log = sub { my ($self,$level,@m)=@_; push @LOG, join(' ',@m); };
  *CNMScripts::wait_for_docker = sub { }; }

#=== MSSQL ==================================================================================
like(CNMScripts::MSSQL->new()->{_cmd}, qr/^docker run --rm -e SQLCMDPASSWORD /, 'mssql: la orden por defecto pasa SQLCMDPASSWORD al contenedor');
{ my $s = CNMScripts::MSSQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.1', 'user'=>'u1', 'pwd'=>$PWD, 'db'=>'d1');
  @LOG=(); unlink "$TMP/argv", "$TMP/env";
  $s->sqlcmd_run('SELECT 1 AS a', {'json'=>1});
  my ($argv,$env) = (slurp("$TMP/argv"), slurp("$TMP/env"));
  like($argv, qr/192\.0\.2\.1,1433 -U u1/, 'mssql sqlcmd_run: la orden se ejecuta, con servidor, puerto y usuario');
  unlike($argv, qr/\Q$PWD\E/, 'mssql sqlcmd_run: la clave no va en la linea de ordenes');
  unlike($argv, qr/(^| )-P( |$)/, 'mssql sqlcmd_run: no hay -P');
  is($env, $PWD, 'mssql sqlcmd_run: la clave va en SQLCMDPASSWORD');
  ok(scalar(@LOG) > 0, 'mssql sqlcmd_run: escribe en el log');
  is(scalar(grep { /\Q$PWD\E/ } @LOG), 0, 'mssql sqlcmd_run: la clave no va en el log');
  ok(! defined $ENV{'SQLCMDPASSWORD'}, 'mssql sqlcmd_run: no deja SQLCMDPASSWORD en el entorno del script'); }
{ my $s = CNMScripts::MSSQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.1', 'user'=>'u1', 'pwd'=>$PWD);
  @LOG=(); unlink "$TMP/argv", "$TMP/env";
  $s->check_remote('192.0.2.1');
  my ($argv,$env) = (slurp("$TMP/argv"), slurp("$TMP/env"));
  unlike($argv, qr/\Q$PWD\E/, 'mssql check_remote: la clave no va en la linea de ordenes');
  is($env, $PWD, 'mssql check_remote: la clave va en SQLCMDPASSWORD');
  is(scalar(grep { /\Q$PWD\E/ } @LOG), 0, 'mssql check_remote: la clave no va en el log'); }

#=== MSSQL check_remote: solo vale si SELECT @@VERSION contesta ===========================
{ my $F2 = "$TMP/fake2";
  for my $c ([ '', 1, 'sin salida: no es una credencial valida' ], [ 'Microsoft SQL Server 2019 (RTM) - 15.0', 0, 'con la version: valida' ]) {
    open(my $h,'>',$F2) or die; print $h "#!/bin/sh\nprintf '%s' '$c->[0]'\nexit 0\n"; close($h); chmod 0755, $F2;
    my $s = CNMScripts::MSSQL->new('cmd'=>$F2, 'host'=>'192.0.2.1', 'user'=>'u1', 'pwd'=>$PWD);
    $s->check_remote('192.0.2.1');
    is($s->err_num(), $c->[1], "mssql check_remote $c->[2]");
  } }

#=== MySQL ==================================================================================
sub defaults_ok {
my ($argv,$pwd,$what)=@_;
	my ($f) = $argv =~ /--defaults-file=(\S+)/;
	ok(defined $f && $argv =~ /^--defaults-file=/, "$what: --defaults-file, la primera opcion (el cliente solo la admite ahi)");
	is(slurp("$TMP/defaults"), "[client]\npassword=\"$pwd\"\n", "$what: la clave va en el fichero de opciones");
	is(slurp("$TMP/mode"), "600\n", "$what: el fichero es 0600");
	ok(defined $f && ! -e $f, "$what: el fichero se borra despues");
}
{ my $s = CNMScripts::MySQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.2', 'port'=>'3307', 'user'=>'u2', 'pwd'=>$PWD, 'db'=>'d2');
  @LOG=(); unlink "$TMP/argv", "$TMP/defaults", "$TMP/mode";
  $s->sqlcmd_run('SELECT 1');
  my $argv = slurp("$TMP/argv");
  like($argv, qr/-h 192\.0\.2\.2 -P 3307 -u u2 /, 'mysql sqlcmd_run: la orden lleva servidor, puerto (-P) y usuario');
  unlike($argv, qr/\Q$PWD\E/, 'mysql sqlcmd_run: la clave no va en la linea de ordenes');
  unlike($argv, qr/(^| )-p\S/, 'mysql sqlcmd_run: no hay -p<clave>');
  defaults_ok($argv, $PWD, 'mysql sqlcmd_run');
  ok(scalar(@LOG) > 0, 'mysql sqlcmd_run: escribe en el log');
  is(scalar(grep { /\Q$PWD\E/ } @LOG), 0, 'mysql sqlcmd_run: la clave no va en el log'); }
{ my $s = CNMScripts::MySQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.2', 'user'=>'u2', 'pwd'=>$PWD);
  @LOG=(); unlink "$TMP/argv", "$TMP/defaults", "$TMP/mode";
  $s->check_remote('192.0.2.2');
  my $argv = slurp("$TMP/argv");
  like($argv, qr/-P 3306 /, 'mysql check_remote: el puerto por defecto, 3306');
  unlike($argv, qr/\Q$PWD\E/, 'mysql check_remote: la clave no va en la linea de ordenes');
  defaults_ok($argv, $PWD, 'mysql check_remote');
  is(scalar(grep { /\Q$PWD\E/ } @LOG), 0, 'mysql check_remote: la clave no va en el log'); }
{ my $raro = 'a"b\\c';
  my $s = CNMScripts::MySQL->new('cmd'=>$FAKE, 'host'=>'192.0.2.2', 'user'=>'u2', 'pwd'=>$raro);
  unlink "$TMP/argv", "$TMP/defaults", "$TMP/mode";
  $s->sqlcmd_run('SELECT 1');
  is(slurp("$TMP/defaults"), "[client]\npassword=\"a\\\"b\\\\c\"\n", 'mysql: comillas y barras de la clave, escapadas en el fichero'); }

done_testing();
