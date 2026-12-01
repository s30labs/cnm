#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba de ProvisionLite::DeviceLock (REG-CNM-Deuda 4.145; PROY-CNM-Provision-Concurrente
# apartados 3.1 y 4). Trabaja en un directorio temporal, nunca en /run/lock/cnm.
# Cada caso tiene que poder ponerse en rojo: si device_lock no bloqueara, fallan los de
# "espera" y "ocupado"; si no soltara, fallan los de "se suelta".
#
#   perl t/PROV_device_lock.t            (desde /opt/crawler/bin, o con -I)
#------------------------------------------------------------------------------
use lib "/opt/crawler/bin";
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use POSIX qw(_exit);
use ProvisionLite::DeviceLock qw(device_lock lock_file LOCK_DIR LOCK_WAIT);

# Si device_lock esperara sin fin, la prueba no se queda colgada: muere y sale en rojo
$SIG{ALRM} = sub { print "not ok - la prueba no termina en 90 s\n"; exit 1; };
alarm(90);

my $BASE = tempdir('prov-lock-XXXXXX', TMPDIR=>1, CLEANUP=>1);
my $DIR  = "$BASE/cnm/provision";
sub L { my %o=@_; return device_lock({ 'dir'=>$DIR, 'poll'=>0.2, %o }); }

# Un hijo que coge el bloqueo, avisa por una tuberia y lo mantiene $secs segundos
sub holder {
my ($id_dev,$secs,$cid)=@_;
	pipe(my $r, my $w) or die "pipe: $!";
	my $pid = fork();
	die "fork: $!" if (! defined $pid);
	if ($pid == 0) {
		close($r);
		my $l = L('id_dev'=>$id_dev, 'cid'=>$cid, 'wait'=>0);
		syswrite($w, $l->{'state'}."\n"); close($w);
		sleep($secs) if ($l->{'state'} eq 'ok');
		_exit(0);
	}
	close($w);
	my $st = <$r>; close($r);
	chomp $st if (defined $st);
	return ($pid, $st);
}

# --- Valores fijados por las decisiones ---------------------------------------
is(LOCK_DIR, '/run/lock/cnm/provision', 'H3: directorio en /run/lock');
is(LOCK_WAIT, 120, 'H1: 120 s de espera maxima');

# --- Nombre del fichero ---------------------------------------------------------
is(lock_file('/d','default',7), '/d/dev-default-7.lock', 'nombre con cid');
is(lock_file('/d',undef,7),     '/d/dev-default-7.lock', 'sin cid: default');
is(lock_file('/d','',7),        '/d/dev-default-7.lock', 'cid vacio: default');
is(lock_file('/d','a/../b c',7),'/d/dev-a_.._b_c-7.lock', 'el cid no puede salir del directorio');

# --- Coger y soltar ---------------------------------------------------------------
{
	my $l = L('id_dev'=>1, 'cid'=>'default');
	is($l->{'state'}, 'ok', 'coge el bloqueo libre');
	is($l->{'waited'}, 0, 'sin esperar');
	ok(-f "$DIR/dev-default-1.lock", 'crea el fichero');
	is(sprintf('%04o', (stat($DIR))[2] & 07777), '0700', 'directorio con 0700');
	is(sprintf('%04o', (stat("$BASE/cnm"))[2] & 07777), '0700', 'y su padre tambien');

	# Otro manejador en el mismo proceso tambien choca (flock es por apertura)
	my $calls = 0;
	my $t0 = time();
	my $b = L('id_dev'=>1, 'cid'=>'default', 'wait'=>2, 'on_wait'=>sub { $calls++ });
	is($b->{'state'}, 'busy', 'ocupado: el mismo equipo no se coge dos veces');
	ok(time()-$t0 >= 2, 'ha esperado el tiempo maximo');
	ok(! exists $b->{'fh'}, 'ocupado no devuelve manejador');
	is($calls, 1, 'on_wait se llama una sola vez');
	like($b->{'msg'}, qr/equipo 1 en curso/, 'mensaje de ocupado');

	is(L('id_dev'=>2, 'cid'=>'default', 'wait'=>0)->{'state'}, 'ok', 'otro equipo no espera');
	is(L('id_dev'=>1, 'cid'=>'otra',    'wait'=>0)->{'state'}, 'ok', 'el mismo id_dev en otro cid no espera');
}
is(L('id_dev'=>1, 'cid'=>'default', 'wait'=>0)->{'state'}, 'ok', 'se suelta al salir del bloque');

# --- Se suelta con next y con die, como en el bucle de equipos -----------------------
foreach my $i (1..2) {
	my $l = L('id_dev'=>5, 'wait'=>0);
	is($l->{'state'}, 'ok', "vuelta $i del bucle: coge el bloqueo (el de la vuelta anterior se solto con next)");
	next;
}
eval { my $l = L('id_dev'=>6, 'wait'=>0); die "fallo\n"; };
is(L('id_dev'=>6, 'wait'=>0)->{'state'}, 'ok', 'se suelta con die');

# --- Entre procesos ---------------------------------------------------------------
{
	my ($pid,$st) = holder(10, 3);
	is($st, 'ok', 'otro proceso coge el bloqueo');
	my $t0 = time();
	my $l = L('id_dev'=>10, 'wait'=>10);
	my $dt = time()-$t0;
	is($l->{'state'}, 'ok', 'espera y lo coge cuando el otro termina');
	ok(($dt >= 2) && ($dt <= 6), "ha esperado al otro proceso ($dt s)");
	ok($l->{'waited'} >= 2, 'waited lo refleja');
	waitpid($pid,0);
}
{
	my ($pid,$st) = holder(11, 60);
	is($st, 'ok', 'otro proceso coge el bloqueo');
	is(L('id_dev'=>11, 'wait'=>1)->{'state'}, 'busy', 'mientras vive, ocupado');
	kill('KILL',$pid); waitpid($pid,0);
	my $l = L('id_dev'=>11, 'wait'=>2);
	is($l->{'state'}, 'ok', 'si el proceso muere, el nucleo suelta el bloqueo');
	is($l->{'waited'}, 0, 'sin esperar');
}

# --- No se puede usar el bloqueo: nolock, sin morir (H2) -----------------------------
{
	open(my $f, '>', "$BASE/fichero") or die; close($f);
	my $l = device_lock({ 'dir'=>"$BASE/fichero/provision", 'id_dev'=>1, 'wait'=>0 });
	is($l->{'state'}, 'nolock', 'directorio imposible: nolock');
	like($l->{'msg'}, qr/no se puede crear/, 'con el motivo');

	mkdir("$BASE/real",0700); mkdir("$BASE/real/provision",0700);
	symlink("$BASE/real/provision","$BASE/real/enlace") or die;
	$l = device_lock({ 'dir'=>"$BASE/real/enlace", 'id_dev'=>1, 'wait'=>0 });
	is($l->{'state'}, 'nolock', 'directorio que es un enlace: nolock');
	like($l->{'msg'}, qr/o es un enlace/, 'y lo dice');

	mkdir("$BASE/abierto",0700); mkdir("$BASE/abierto/provision",0700); chmod(0777,"$BASE/abierto/provision");
	$l = device_lock({ 'dir'=>"$BASE/abierto/provision", 'id_dev'=>1, 'wait'=>0 });
	is($l->{'state'}, 'nolock', 'directorio con escritura para otros: nolock');
	like($l->{'msg'}, qr/0777/, 'con los permisos en el motivo');

	mkdir("$BASE/padre",0777); chmod(0777,"$BASE/padre"); mkdir("$BASE/padre/provision",0700);
	$l = device_lock({ 'dir'=>"$BASE/padre/provision", 'id_dev'=>1, 'wait'=>0 });
	is($l->{'state'}, 'nolock', 'padre con escritura para otros: nolock');

	symlink("$BASE/otro","$DIR/dev-default-20.lock") or die;
	$l = L('id_dev'=>20, 'wait'=>0);
	is($l->{'state'}, 'nolock', 'fichero de bloqueo que es un enlace: no lo sigue');
	ok(! -e "$BASE/otro", 'y no crea el destino');

	foreach my $bad (undef, 0, 'x', '1;2', '1,2') {
		my $show = (defined $bad) ? $bad : 'undef';
		is(L('id_dev'=>$bad, 'wait'=>0)->{'state'}, 'nolock', "id_dev $show: nolock");
	}
}

done_testing();
