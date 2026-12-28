#####################################################################################################
# Fichero: (Testbed::Walk.pm)
# Descripcion:
#	El recorrido SNMP de un equipo, capturado con
#	  snmpbulkwalk -On -Oe -Ox <equipo> .1     (cnm-control snmp capture)
#	y servido por cnm-testbed-replay (pass_persist de net-snmp) en el snmpd del appliance de
#	pruebas: el banco de replica de cnm-testbed (N4). Funciones puras: reciben texto y
#	devuelven estructuras; leer y escribir ficheros lo hacen cnm-testbed y el agente.
#	Diseno: cnm-docs, PROY-CNM-Metricas-Nuevas-Plan §4.7.
#
#	El formato (net-snmp, medido con 5.9.4): una linea "OID = TIPO: valor" por variable; un
#	Hex-STRING largo sigue en las lineas siguientes, solo con bytes en hexadecimal; la cadena
#	vacia sale como "OID = """; el final de la MIB, como "OID = No more variables left...".
#	Con -Ot los Timeticks salen sin su tipo: por eso no se captura con -Ot.
#	Opaque no se sirve: pass_persist no lo reproduce (medido: Opaque: Float sale como
#	OPAQUE: 0F); esas variables se cuentan y no se sirven.
#
#	Donde se registra la replica (registration_points): lo que el snmpd del appliance ya
#	sirve gana, aunque la replica lleve prioridad, salvo si se registra en el mismo punto
#	que el modulo propio (medido: -p 1 en .1.3 pierde; en .1.3.6.1.2.1.2.2, ifTable, y en
#	.1.3.6.1.2.1.1.2, sysObjectID, gana). Por defecto (A1):
#	  - las ramas de fabricante del recorrido (.1.3.6.1.4.1.N), salvo las que el appliance
#	    ya sirve (las quita cnm-testbed antes, preguntando al snmpd);
#	  - la identidad del equipo: sysDescr, sysObjectID, sysContact, sysName, sysLocation y
#	    sysORTable. El asistente saca de ahi los fabricantes que mira
#	    (Crawler/SNMP.pm:988-1020, sysObjectID y sysORTable): sin ellos no veria el plugin.
#	Con --mib2 (A2), ademas los subarboles de MIB-2 que se pidan.
# Set Tab=3
#####################################################################################################
package Testbed::Walk;
$VERSION='1.00';
use strict;
require Exporter;
our @ISA = qw(Exporter);
our @EXPORT_OK = qw(ENTERPRISES IDENTITY_POINTS parse_walk walk_text in_subtree next_in vendor_branches
						 registration_points compare_walks parse_points snmp_conf_text);
use Testbed::Agent qw(oid_cmp);

use constant ENTERPRISES => '.1.3.6.1.4.1';
use constant IDENTITY_POINTS => ( '.1.3.6.1.2.1.1.1', '.1.3.6.1.2.1.1.2', '.1.3.6.1.2.1.1.4', '.1.3.6.1.2.1.1.5',
											 '.1.3.6.1.2.1.1.6', '.1.3.6.1.2.1.1.9' );

# Tipos de snmpwalk -> tipos de pass_persist
my %TYPE = ( 'INTEGER'=>'integer', 'Gauge32'=>'gauge', 'Counter32'=>'counter', 'Counter64'=>'counter64',
				 'IpAddress'=>'ipaddress', 'OID'=>'objectid', 'Hex-STRING'=>'octet', 'STRING'=>'string',
				 'Timeticks'=>'timeticks', 'UInteger32'=>'unsigned' );

#----------------------------------------------------------------------------
# parse_walk($text) -> { val=>{oid=>[tipo,valor]}, oids=>[ordenados], lines=>N, vars=>N,
#                        opaque=>[oid,...], unknown=>[linea,...], end=>0|1 }
#	vars: variables leidas (las servidas mas las Opaque); unknown: lineas que no se entienden
#	(un recorrido con alguna no es fiable: cnm-testbed no lo carga)
#----------------------------------------------------------------------------
sub parse_walk {
my $text=shift;
	my %r = ( val=>{}, oids=>[], lines=>0, vars=>0, opaque=>[], unknown=>[], end=>0 );
	my $last;
	foreach my $l (split(/\n/, (defined $text) ? $text : '')) {
		$l =~ s/\r$//;
		$r{lines}++;
		if ($l =~ /^(\.\d+(?:\.\d+)*) = (.*)$/) {
			my ($o,$rest)=($1,$2); $last=undef;
			if ($rest =~ /^No more variables left/) { $r{end}=1; next; }
			if ($rest =~ /^(No Such Object|No Such Instance)/) { next; }
			$r{vars}++;
			if ($rest eq '""') { $r{val}{$o}=['string','']; $last=$o; next; }
			if ($rest =~ /^Opaque:/) { push @{$r{opaque}}, $o; next; }
			if ($rest =~ /^([A-Za-z0-9-]+): ?(.*)$/ && $TYPE{$1}) {
				my ($t,$v)=($TYPE{$1},$2);
				$v =~ s/\s+$//;
				if ($t eq 'timeticks') { if ($v =~ /^\((\d+)\)/) { $v=$1; } else { push @{$r{unknown}}, $l; $r{vars}--; next; } }
				elsif ($t =~ /^(integer|gauge|counter|counter64|unsigned)$/) {
					if ($v =~ /^(-?\d+)/) { $v=$1; } else { push @{$r{unknown}}, $l; $r{vars}--; next; }
				}
				$r{val}{$o}=[$t,$v]; $last=$o; next;
			}
			push @{$r{unknown}}, $l; $r{vars}--; next;
		}
		# Continuacion de un Hex-STRING
		if ((defined $last) && ($r{val}{$last}[0] eq 'octet') && ($l =~ /^[0-9A-F]{2}( [0-9A-F]{2})* ?$/)) {
			$l =~ s/\s+$//;
			$r{val}{$last}[1] .= (($r{val}{$last}[1] eq '') ? '' : ' ').$l;
			next;
		}
		next if ($l =~ /^\s*$/);
		push @{$r{unknown}}, $l;
	}
	$r{oids} = [ sort { oid_cmp($a,$b) } keys %{$r{val}} ];
	return \%r;
}

#----------------------------------------------------------------------------
# walk_text($w) -> el recorrido como texto normalizado, una variable por linea:
#	"OID tipo valor" (para comparar dos recorridos)
#----------------------------------------------------------------------------
sub walk_text {
my $w=shift;
	return join('', map { "$_ $w->{val}{$_}[0] $w->{val}{$_}[1]\n" } @{$w->{oids}});
}

#----------------------------------------------------------------------------
# in_subtree($oid,$sub) -> 1 si $oid es $sub o esta por debajo
#----------------------------------------------------------------------------
sub in_subtree {
my ($oid,$sub)=@_;
	return (($oid eq $sub) || (index($oid, "$sub.") == 0)) ? 1 : 0;
}

#----------------------------------------------------------------------------
# next_in($w,$oid,$sub) -> el OID siguiente a $oid dentro de $sub, o undef
#	(el agente solo responde dentro de su subarbol: fuera, NONE, y snmpd sigue por el
#	siguiente registro)
#----------------------------------------------------------------------------
sub next_in {
my ($w,$oid,$sub)=@_;
	my $o = $w->{oids};
	# Desde antes del subarbol, su primera variable (la raiz incluida, si fuera una)
	my $from = (oid_cmp($oid,$sub) < 0) ? $sub : $oid;
	my $incl = ($from ne $oid) ? 1 : 0;
	my ($lo,$hi)=(0,scalar(@$o));
	while ($lo < $hi) { my $m=int(($lo+$hi)/2); my $c=oid_cmp($o->[$m],$from); if (($c < 0) || (($c == 0) && (! $incl))) { $lo=$m+1; } else { $hi=$m; } }
	return undef if ($lo >= @$o);
	return in_subtree($o->[$lo],$sub) ? $o->[$lo] : undef;
}

#----------------------------------------------------------------------------
# vendor_branches($w) -> las ramas .1.3.6.1.4.1.N del recorrido, ordenadas
#----------------------------------------------------------------------------
sub vendor_branches {
my $w=shift;
	my %b=();
	my $e=ENTERPRISES;
	foreach my $o (@{$w->{oids}}) { $b{"$e.$1"}=1 if ($o =~ /^\Q$e\E\.(\d+)(\.|$)/); }
	return [ sort { oid_cmp($a,$b) } keys %b ];
}

#----------------------------------------------------------------------------
# parse_points($text) -> ([OID,...], error): la lista de --mib2, OID numericos de MIB-2
#	separados por comas
#----------------------------------------------------------------------------
sub parse_points {
my $t=shift;
	return ([],'') if ((! defined $t) || ($t eq ''));
	my @p=();
	foreach my $x (split(/,/,$t)) {
		$x =~ s/^\s+|\s+$//g;
		return (undef,"--mib2: '$x' no es un OID numerico (.1.3.6.1.2.1...)") if ($x !~ /^\.1\.3\.6\.1\.2\.1(\.\d+)+$/);
		push @p, $x;
	}
	return (\@p,'');
}

#----------------------------------------------------------------------------
# registration_points($w,\@served,\@mib2) -> [ [punto, motivo], ... ], [ [rama, motivo], ... ]
#	Los puntos donde se registra la replica y las ramas de fabricante que no se registran.
#	\@served: ramas de fabricante que el snmpd del appliance ya sirve (las mira cnm-testbed).
#	Un punto que no tiene nada en el recorrido se registra igual si es de identidad o de
#	--mib2: asi tapa lo del appliance (el equipo no tiene ese objeto).
#----------------------------------------------------------------------------
sub registration_points {
my ($w,$served,$mib2)=@_;
	my %srv = map { $_=>1 } @{ $served || [] };
	my (@p,@skip);
	foreach my $b (@{ vendor_branches($w) }) {
		if ($srv{$b}) { push @skip, [ $b, 'la sirve el snmpd del appliance' ]; next; }
		push @p, [ $b, 'fabricante' ];
	}
	push @p, [ $_, 'identidad' ] foreach (IDENTITY_POINTS);
	my %have = map { $_->[0]=>1 } @p;
	foreach my $m (@{ $mib2 || [] }) { push @p, [ $m, 'mib2' ] if (! $have{$m}); $have{$m}=1; }
	return ([ sort { oid_cmp($a->[0],$b->[0]) } @p ], \@skip);
}

#----------------------------------------------------------------------------
# compare_walks($file,$served,$sub) -> { same=>N, diff=>[texto,...], missing=>[oid,...], extra=>[oid,...] }
#	Lo que sirve la replica ($served, recorrido de 127.0.0.1) frente al fichero, dentro de
#	$sub. missing: en el fichero y no servido; extra: servido y no en el fichero (lo del
#	appliance: la replica no gana en ese punto).
#----------------------------------------------------------------------------
sub compare_walks {
my ($f,$s,$sub)=@_;
	my %r = ( same=>0, diff=>[], missing=>[], extra=>[] );
	my @fo = grep { in_subtree($_,$sub) } @{$f->{oids}};
	my %so = map { $_=>1 } grep { in_subtree($_,$sub) } @{$s->{oids}};
	foreach my $o (@fo) {
		if (! $so{$o}) { push @{$r{missing}}, $o; next; }
		delete $so{$o};
		my ($a,$b)=($f->{val}{$o},$s->{val}{$o});
		if (($a->[0] eq $b->[0]) && ($a->[1] eq $b->[1])) { $r{same}++; }
		else { push @{$r{diff}}, "$o fichero $a->[0] $a->[1] / replica $b->[0] $b->[1]"; }
	}
	$r{extra} = [ sort { oid_cmp($a,$b) } keys %so ];
	return \%r;
}

#----------------------------------------------------------------------------
# snmp_conf_text($dev) -> (texto de snmp.conf, error): con lo que se pregunta a la replica en
#	127.0.0.1, como lo pregunta el motor. $dev: {version, community} o, con version 3, los
#	campos de su perfil de profiles_snmpv3 (sec_name, sec_level, auth_proto, auth_pass,
#	priv_proto, priv_pass). Lo mismo que CNMControl::SNMPCapture::conf_text.
#----------------------------------------------------------------------------
my %V3 = ( sec_name=>'defSecurityName', sec_level=>'defSecurityLevel', auth_proto=>'defAuthType',
			  auth_pass=>'defAuthPassphrase', priv_proto=>'defPrivType', priv_pass=>'defPrivPassphrase' );
sub snmp_conf_text {
my $d=shift;
	my $v = defined $d->{version} ? $d->{version} : '';
	return (undef, "el equipo no tiene SNMP (version $v)") if ($v !~ /^[123]$/);
	if ($v eq '3') {
		return (undef, "el perfil SNMPv3 no tiene usuario (sec_name)") if ((! defined $d->{sec_name}) || ($d->{sec_name} eq ''));
		# net-snmp no distingue mayusculas en el nivel (medido con 5.9.4: AuthPriv, authpriv y
		# AUTHPRIV valen; la consola guarda AuthPriv, medido en cnm-11-8-test el 28-dic-2026)
		my %LV = ( 'noauthnopriv'=>'noAuthNoPriv', 'authnopriv'=>'authNoPriv', 'authpriv'=>'authPriv' );
		my $lv = (defined $d->{sec_level}) ? $LV{lc $d->{sec_level}} : undef;
		return (undef, "nivel SNMPv3 no valido: ".(defined $d->{sec_level} ? $d->{sec_level} : '')) if (! $lv);
		$d = { %$d, sec_level=>$lv };
		my $t = "defVersion 3\n";
		foreach my $k (qw(sec_name sec_level auth_proto auth_pass priv_proto priv_pass)) {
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

1;
__END__
