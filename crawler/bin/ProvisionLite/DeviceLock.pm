#####################################################################################################
# Fichero: (ProvisionLite::DeviceLock.pm)
# Descripcion:
#	Bloqueo por equipo de la provision (REG-CNM-Deuda 4.145; PROY-CNM-Provision-Concurrente,
#	apartado 3.1).
#
#	Dos provisiones del mismo equipo a la vez sacan la misma foto de la plantilla, calculan
#	los mismos movimientos de instancias y las dos intercambian los RRD: la segunda deshace
#	lo que hizo la primera. Con este bloqueo, la segunda espera a que la primera termine el
#	equipo, como mucho LOCK_WAIT segundos.
#
#	Un fichero por equipo en LOCK_DIR, con flock. El bloqueo dura lo que viva el manejador:
#	quien llama guarda el resultado en una variable del cuerpo de su bucle y el bloqueo se
#	suelta al salir de ella (por el final, por next, por return o por die). Si el proceso
#	muere, lo suelta el nucleo. Los ficheros no se borran: borrarlos abriria otra carrera.
#
#	device_lock no muere nunca: devuelve el estado y quien llama decide.
#		ok      bloqueo cogido (fh), despues de esperar 'waited' segundos
#		busy    otro proceso lo tiene desde hace 'wait' segundos o mas: no se provisiona
#		nolock  no se puede usar el bloqueo (directorio, fichero o flock): se sigue sin
#		        bloqueo y se avisa (decision H2)
# Set Tab=3
#####################################################################################################
package ProvisionLite::DeviceLock;
$VERSION='1.00';
use strict;
use Fcntl qw(:flock :mode O_WRONLY O_CREAT O_NOFOLLOW);
use POSIX qw(EWOULDBLOCK EAGAIN);
use File::Basename qw(dirname);
require Exporter;
our @ISA = qw(Exporter);
our @EXPORT_OK = qw(device_lock lock_file LOCK_DIR LOCK_WAIT);

# Directorio en memoria (decision H3) y espera maxima por equipo (decision H1)
use constant LOCK_DIR  => '/run/lock/cnm/provision';
use constant LOCK_WAIT => 120;

#----------------------------------------------------------------------------
# lock_file($dir,$cid,$id_dev) -> ruta del fichero de bloqueo de un equipo
# Sin cid se toma 'default', el de cnm-watch y el de un appliance con una sola base.
# Del cid solo pasan letras, numeros, '_', '.' y '-' (es parte de un nombre de fichero).
#----------------------------------------------------------------------------
sub lock_file {
my ($dir,$cid,$id_dev)=@_;

	$cid = 'default' if ((! defined $cid) || ($cid eq ''));
	$cid =~ s/[^A-Za-z0-9_.-]/_/g;
	return "$dir/dev-$cid-$id_dev.lock";
}

#----------------------------------------------------------------------------
# _safe_dir($dir) -> '' si se puede usar, o el motivo si no
# Crea el directorio y sus padres que falten con 0700. El directorio y su padre tienen
# que ser directorios de verdad (no enlaces), del usuario que corre, y sin escritura para
# grupo ni otros: /run/lock es de escritura para todos y nadie debe poder adelantarse a
# crear /run/lock/cnm para controlar los bloqueos.
#----------------------------------------------------------------------------
sub _safe_dir {
my ($dir)=@_;

	my $path='';
	foreach my $part (grep { $_ ne '' } split(m{/},$dir)) {
		$path .= "/$part";
		next if (-d $path);
		mkdir($path,0700) or (-d $path) or return "no se puede crear $path: $!";
	}
	foreach my $d ($dir, dirname($dir)) {
		my @st = lstat($d);
		return "no se puede consultar $d: $!" if (! @st);
		return "$d no es un directorio (o es un enlace)" if (! S_ISDIR($st[2]));
		return "$d no es del usuario $>" if ($st[4] != $>);
		return sprintf("%s tiene permisos %04o: no puede tener escritura para grupo ni otros",$d,S_IMODE($st[2])) if ($st[2] & 022);
	}
	return '';
}

#----------------------------------------------------------------------------
# device_lock(\%o) -> { state=>'ok'|'busy'|'nolock', fh=>, waited=>s, file=>, msg=> }
#
# %o: cid, id_dev (obligatorio, entero > 0)
#     wait     espera maxima en segundos (LOCK_WAIT)
#     dir      directorio de los bloqueos (LOCK_DIR; las pruebas usan otro)
#     on_wait  sub que se llama una vez, al empezar a esperar
#     poll     segundos entre intentos (1)
#----------------------------------------------------------------------------
sub device_lock {
my ($o)=@_;

	my $wait = (defined $o->{'wait'}) ? $o->{'wait'} : LOCK_WAIT;
	my $dir  = (defined $o->{'dir'})  ? $o->{'dir'}  : LOCK_DIR;
	my $poll = (defined $o->{'poll'}) ? $o->{'poll'} : 1;
	my $id_dev = $o->{'id_dev'};
	my %r = ( 'state'=>'nolock', 'waited'=>0, 'file'=>'', 'msg'=>'' );

	if ((! defined $id_dev) || ($id_dev !~ /^\d+$/) || ($id_dev == 0)) {
		$r{'msg'} = 'id_dev no valido ('.((defined $id_dev) ? $id_dev : 'undef').')';
		return \%r;
	}
	my $why = _safe_dir($dir);
	if ($why ne '') { $r{'msg'}=$why; return \%r; }

	my $f = lock_file($dir,$o->{'cid'},$id_dev);
	$r{'file'}=$f;
	my $fh;
	if (! sysopen($fh,$f,O_WRONLY|O_CREAT|O_NOFOLLOW,0600)) {
		$r{'msg'} = "no se puede abrir $f: $!";
		return \%r;
	}
	my $t0 = time();
	my $said = 0;
	while (1) {
		if (flock($fh, LOCK_EX|LOCK_NB)) {
			$r{'state'}='ok'; $r{'fh'}=$fh; $r{'waited'}=time()-$t0;
			return \%r;
		}
		if (($! != EWOULDBLOCK) && ($! != EAGAIN)) {
			$r{'msg'} = "no se puede bloquear $f: $!";
			close($fh);
			return \%r;
		}
		my $waited = time()-$t0;
		if ($waited >= $wait) {
			$r{'state'}='busy'; $r{'waited'}=$waited;
			$r{'msg'} = "otra provision del equipo $id_dev en curso; se ha esperado $waited s";
			close($fh);
			return \%r;
		}
		if ((! $said++) && (ref($o->{'on_wait'}) eq 'CODE')) { $o->{'on_wait'}->(); }
		select(undef,undef,undef,$poll);
	}
}

1;
__END__
