#####################################################################################################
# Fichero: (CNMControl::SNMPCapture.pm)
# Descripcion:
#	cnm-control snmp capture: el recorrido SNMP de un equipo de CNM, para servirlo en un
#	appliance de pruebas con cnm-testbed replay (N4; cnm-docs, PROY-CNM-Metricas-Nuevas-Plan
#	§4.7). Solo lectura: un snmpbulkwalk (v2c) o snmpwalk (v1) de .1 con el SNMP del equipo.
#
#	  snmpbulkwalk -On -Oe -Ox -t 5 -r 1 IP .1
#	  -On OID numericos, -Oe enumerados en numero, -Ox cadenas en hexadecimal: la salida es la
#	  del paquete, sin depender de las MIB (que ademas no se cargan: MIBDIRS vacio). Sin -Ot,
#	  que quita el tipo a los Timeticks.
#
#	La community no va en la linea de ordenes (se veria en ps) ni en la salida: va en un
#	snmp.conf (modo 600) de un directorio temporal (700) que se borra al terminar
#	(SNMPCONFPATH).
#	La identidad del equipo (sysDescr, sysObjectID, sysContact, sysName, sysLocation) se pide
#	ademas con un GET y se anade si el recorrido no la trae: el NAS wwmqnapprd01 la da a un GET
#	pero no al recorrer el arbol (medido en wwcnmprd03 el 28-dic-2026), y el motor la lee con
#	GET (sysObjectID: de ahi saca el fabricante, Crawler/SNMP.pm:988-1020). Con SNMPv3, igual: el usuario y sus claves (las de su perfil de
#	profiles_snmpv3, como las usa el motor) van en ese snmp.conf. El recorrido lleva datos del
#	cliente: se escribe en modo 600.
# Set Tab=3
#####################################################################################################
package CNMControl::SNMPCapture;
use strict;
use warnings;
use File::Temp qw(tempdir);
use Digest::SHA qw(sha256_hex);
use Fcntl qw(O_WRONLY O_CREAT O_EXCL);

# Las de net-snmp de CNM primero (/usr/local/bin/snmpwalk es un enlace a /opt/snmp/bin, medido
# en cnm-11-8-test el 28-dic-2026; alli no hay /usr/local/bin/snmpbulkwalk)
our @WALKERS_BULK = ('/usr/local/bin/snmpbulkwalk', '/opt/snmp/bin/snmpbulkwalk', '/usr/bin/snmpbulkwalk');
our @WALKERS_V1 = ('/usr/local/bin/snmpwalk', '/opt/snmp/bin/snmpwalk', '/usr/bin/snmpwalk');
our @GETTERS    = ('/usr/local/bin/snmpget', '/opt/snmp/bin/snmpget', '/usr/bin/snmpget');
our @IDENTITY   = ('.1.3.6.1.2.1.1.1.0', '.1.3.6.1.2.1.1.2.0', '.1.3.6.1.2.1.1.4.0', '.1.3.6.1.2.1.1.5.0', '.1.3.6.1.2.1.1.6.0');
my %V3 = ( sec_name=>'defSecurityName', sec_level=>'defSecurityLevel', auth_proto=>'defAuthType',
			  auth_pass=>'defAuthPassphrase', priv_proto=>'defPrivType', priv_pass=>'defPrivPassphrase' );
our @V3_FIELDS = qw(sec_name sec_level auth_proto auth_pass priv_proto priv_pass);
sub v3_fields { return @V3_FIELDS; }

#----------------------------------------------------------------------------
# conf_text($dev) -> (texto de snmp.conf, error). $dev: {version, community} o, con
#	version 3, {sec_name, sec_level, auth_proto, auth_pass, priv_proto, priv_pass} (su perfil)
#----------------------------------------------------------------------------
sub conf_text {
my $d=shift;
	my $v = defined $d->{version} ? $d->{version} : '';
	return (undef, "el equipo no tiene SNMP (version $v)") if ($v !~ /^[123]$/);
	if ($v eq '3') {
		return (undef, "el equipo usa SNMPv3 y su perfil no tiene usuario (sec_name)") if ((! defined $d->{sec_name}) || ($d->{sec_name} eq ''));
		# net-snmp no distingue mayusculas en el nivel (medido con 5.9.4: AuthPriv, authpriv y
		# AUTHPRIV valen; la consola guarda AuthPriv, medido en cnm-11-8-test el 28-dic-2026)
		my %LV = ( 'noauthnopriv'=>'noAuthNoPriv', 'authnopriv'=>'authNoPriv', 'authpriv'=>'authPriv' );
		my $lv = (defined $d->{sec_level}) ? $LV{lc $d->{sec_level}} : undef;
		return (undef, "nivel SNMPv3 no valido: ".(defined $d->{sec_level} ? $d->{sec_level} : '')) if (! $lv);
		$d = { %$d, sec_level=>$lv };
		my $t = "defVersion 3\n";
		foreach my $k (@V3_FIELDS) {
			next if ((! defined $d->{$k}) || ($d->{$k} eq ''));
			next if (($k =~ /^priv_/) && ($d->{sec_level} ne 'authPriv'));
			next if (($k =~ /^auth_/) && ($d->{sec_level} eq 'noAuthNoPriv'));
			return (undef, "el perfil SNMPv3 tiene espacios o '#' en $k: no se puede escribir en snmp.conf") if ($d->{$k} =~ /[\s#]/);
			$t .= "$V3{$k} $d->{$k}\n";
		}
		return ($t, '');
	}
	return (undef, "el equipo no tiene community") if ((! defined $d->{community}) || ($d->{community} eq ''));
	return (undef, "la community del equipo tiene espacios o '#': no se puede escribir en snmp.conf") if ($d->{community} =~ /[\s#]/);
	return ("defCommunity $d->{community}\ndefVersion ".(($v eq '1') ? '1' : '2c')."\n", '');
}

#----------------------------------------------------------------------------
# secrets($dev) -> los valores que no pueden salir en pantalla (community o claves v3)
#----------------------------------------------------------------------------
sub secrets {
my $d=shift;
	return grep { (defined $_) && (length($_) >= 3) } (($d->{version} || '') eq '3') ? ($d->{auth_pass}, $d->{priv_pass}) : ($d->{community});
}

#----------------------------------------------------------------------------
# v3_profile($dbh,$ref) -> {campos del perfil} o undef: el perfil de un equipo v3, por su
#	nombre o por su id (devices.community), como Crawler::Store::get_profiles_snmpv3
#----------------------------------------------------------------------------
sub v3_profile {
my ($dbh,$ref)=@_;
	my $col = ($ref =~ /^\d+$/) ? 'id_profile' : 'profile_name';
	return $dbh->selectrow_hashref("SELECT ".join(',',@V3_FIELDS)." FROM profiles_snmpv3 WHERE $col=?", undef, $ref);
}

#----------------------------------------------------------------------------
# summary($text) -> { lines, vars, end, first, last }: variables (lineas "OID = ..." que no son
#	el final de la MIB ni "No Such"), si termina en el final de la MIB, y el primer y el ultimo OID
#----------------------------------------------------------------------------
sub summary {
my $t=shift;
	my %s=(lines=>0, vars=>0, end=>0, first=>'', last=>'');
	foreach my $l (split(/\n/, (defined $t) ? $t : '')) {
		$s{lines}++;
		next if ($l !~ /^(\.\d+(?:\.\d+)*) = (.*)$/);
		my ($o,$r)=($1,$2);
		if ($r =~ /^No more variables left/) { $s{end}=1; next; }
		next if ($r =~ /^No Such (Object|Instance)/);
		$s{vars}++;
		$s{first}=$o if ($s{first} eq '');
		$s{last}=$o;
	}
	return \%s;
}

#----------------------------------------------------------------------------
# getter($walker) -> snmpget junto a la orden que recorre, o el primero que existe
#----------------------------------------------------------------------------
sub getter {
my $w=shift;
	(my $g = $w) =~ s{/[^/]+$}{/snmpget};
	return $g if (-x $g);
	foreach my $x (@GETTERS) { return $x if (-x $x); }
	return undef;
}

#----------------------------------------------------------------------------
# merge_identity($walk,$get) -> (texto, [OID anadidos]): anade al recorrido las variables del
#	GET que no trae (las que no son "No Such"), al principio, con sus lineas de continuacion
#----------------------------------------------------------------------------
sub merge_identity {
my ($walk,$get)=@_;
	my %have = map { /^(\.\d+(?:\.\d+)*) = / ? ($1=>1) : () } split(/\n/, $walk);
	my $add = '';
	my @oids = ();
	my $keep = 0;
	foreach my $l (split(/\n/, (defined $get) ? $get : '')) {
		if ($l =~ /^(\.\d+(?:\.\d+)*) = (.*)$/) {
			my ($o,$r)=($1,$2);
			$keep = (! $have{$o}) && ($r !~ /^No Such (Object|Instance)/) && ($r !~ /^No more variables/);
			if ($keep) { $add .= "$l\n"; push @oids, $o; }
			next;
		}
		$add .= "$l\n" if ($keep);	# continuacion de un Hex-STRING
	}
	return ($add.$walk, \@oids);
}

#----------------------------------------------------------------------------
# walker($version) -> la orden que recorre (la primera que existe), o undef
#----------------------------------------------------------------------------
sub walker {
my $v=shift;
	foreach my $w (($v eq '1') ? @WALKERS_V1 : @WALKERS_BULK) { return $w if (-x $w); }
	return undef;
}

#----------------------------------------------------------------------------
# capture(%o) -> { rc, file, sha256, summary, err, walker, secs }  (muere ante un error de uso)
#	o: dev => {ip, version, community o los campos v3}, out => fichero (no puede existir), walker => orden
#	(pruebas), timeout, retries
#	rc: el de la orden. Si no es 0 o no hay ninguna variable, el fichero se borra.
#	err: la primera linea de su stderr, sin la community.
#----------------------------------------------------------------------------
sub capture {
my %o=@_;
	my $d = $o{dev};
	my ($conf,$ce) = conf_text($d);
	die "$ce\n" if ($ce);
	die "la IP del equipo no es valida: $d->{ip}\n" if ((! defined $d->{ip}) || ($d->{ip} !~ /^[0-9A-Za-z.:_-]+$/));
	my $w = $o{walker} || walker($d->{version});
	die "no existe ".(($d->{version} eq '1') ? join(' ni ',@WALKERS_V1) : join(' ni ',@WALKERS_BULK))."\n" if ((! $w) || (! -x $w));
	my $out = $o{out};
	die "falta el fichero de salida\n" if ((! defined $out) || ($out eq ''));
	die "$out ya existe: no se sobrescribe\n" if (-e $out);
	my $tmp = tempdir('cnm-control-capture.XXXXXX', TMPDIR=>1, CLEANUP=>1);
	chmod(0700,$tmp);
	mkdir("$tmp/mibs",0700) or die "$tmp/mibs: $!\n";
	my $old = umask(077);
	open(my $cf,'>',"$tmp/snmp.conf") or die "$tmp/snmp.conf: $!\n";
	print $cf $conf; close($cf);
	my $fh;
	sysopen($fh, $out, O_WRONLY|O_CREAT|O_EXCL, 0600) or do { umask($old); die "no se puede crear $out: $!\n"; };
	close($fh);
	umask($old);
	chmod(0600,$out);
	my $t0 = time();
	my $pid = fork();
	die "fork: $!\n" if (! defined $pid);
	if ($pid == 0) {
		$ENV{SNMPCONFPATH}=$tmp; $ENV{MIBDIRS}="$tmp/mibs"; $ENV{MIBS}='';
		open(STDOUT,'>',$out) or exit 126;
		open(STDERR,'>',"$tmp/err") or exit 126;
		exec($w,'-On','-Oe','-Ox','-t',(defined $o{timeout} ? $o{timeout} : 5),'-r',(defined $o{retries} ? $o{retries} : 1),$d->{ip},'.1') or exit 127;
	}
	waitpid($pid,0);
	my $rc = $? >> 8;
	my %r = ( rc=>$rc, walker=>$w, secs=>time()-$t0, err=>'' );
	if (open(my $ef,'<',"$tmp/err")) {
		my @e = grep { /\S/ } <$ef>; close($ef);
		if (@e) { (my $e=$e[0]) =~ s/\s+$//; $e =~ s/\Q$_\E/***/g foreach (secrets($d)); $r{err}=$e; }
	}
	my $text = '';
	if (open(my $of,'<',$out)) { local $/; $text = <$of>; $text = '' if (! defined $text); close($of); }
	$r{summary} = summary($text);
	if (($rc != 0) || (! $r{summary}{vars})) { unlink($out); return \%r; }
	# La identidad, con un GET (el recorrido puede no traerla)
	$r{identity} = [];
	my $g = $o{getter} || getter($w);
	if ($g && (-x $g)) {
		my $gp = fork();
		die "fork: $!\n" if (! defined $gp);
		if ($gp == 0) {
			$ENV{SNMPCONFPATH}=$tmp; $ENV{MIBDIRS}="$tmp/mibs"; $ENV{MIBS}='';
			open(STDOUT,'>',"$tmp/get") or exit 126;
			open(STDERR,'>',"$tmp/get.err") or exit 126;
			exec($g,'-On','-Oe','-Ox','-t',(defined $o{timeout} ? $o{timeout} : 5),'-r',(defined $o{retries} ? $o{retries} : 1),$d->{ip},@IDENTITY) or exit 127;
		}
		waitpid($gp,0);
		$r{get_rc} = $? >> 8;
		my $gt = '';
		if (open(my $gf,'<',"$tmp/get")) { local $/; $gt = <$gf>; $gt = '' if (! defined $gt); close($gf); }
		my ($merged,$added) = merge_identity($text,$gt);
		if (@$added) {
			open(my $wf,'>',$out) or die "$out: $!\n"; print $wf $merged; close($wf) or die "$out: $!\n";
			chmod(0600,$out);
			$text = $merged;
			$r{identity} = $added;
			$r{summary} = summary($text);
		}
	}
	else { $r{get_rc} = -1; }
	$r{file} = $out;
	$r{sha256} = sha256_hex($text);
	return \%r;
}

1;
__END__
