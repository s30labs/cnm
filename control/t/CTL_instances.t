#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of CNMControl::Instances: the text and the key of an instance from its label, with
# labels measured in cnm-11-8-test and wwcnmprd03 (30-nov-2026), and the selectors.
#
#   cd /opt/cnm/control && perl t/CTL_instances.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use CNMControl::Instances;

my ($R,$re) = CNMControl::Instances::rules();
is($re, '', 'reglas leidas');
ok($R->{disk_mibhost} && $R->{traffic_mibii_if}, '... con disk_mibhost y las interfaces');

# label, descr of the subtype, subtype, text, key
my @c = (
	[ 'USO DE DISCO / (cnm-11-8-test.s30.local)',                 'USO DE DISCO', 'disk_mibhost', '/', '/' ],
	[ 'USO DE DISCO /run/user/1000 (cnm-11-8-test.s30.local)',    'USO DE DISCO', 'disk_mibhost', '/run/user/1000', '/run/user/1000' ],
	[ 'USO DE DISCO Physical memory (cnm-11-8-test.s30.local)',   'USO DE DISCO', 'disk_mibhost', 'Physical memory', 'Physical memory' ],
	[ 'USO DE DISCO D:\\ (wwrdsqlprd11.areas.net)',                'USO DE DISCO', 'disk_mibhost', 'D:\\', 'D:' ],
	[ 'USO DE DISCO E:\\ Label:New Volume (FRBI4BOPRD03.areas-fr.net)', 'USO DE DISCO', 'disk_mibhost', 'E:\\ Label:New Volume', 'E:' ],
	[ 'USO DE DISCO D:\\ Label: (hypappsrv2020.areas2.com)',       'USO DE DISCO', 'disk_mibhost', 'D:\\ Label:', 'D:' ],
	[ 'USO DE DISCO C:\\\\ Label:OS (x.local)',                    'USO DE DISCO', 'disk_mibhost', 'C:\\ Label:OS', 'C:' ],
	[ 'TRAFICO EN INTERFAZ  eth0 (cnm-11-8-test.s30.local)',       'TRAFICO EN INTERFAZ ', 'traffic_mibii_if', 'eth0', 'eth0' ],
	[ 'TRAFICO EN INTERFAZ  WAN Miniport (IP). (WWDWCXXPRD01.areas.net)', 'TRAFICO EN INTERFAZ', 'traffic_mibii_if', 'WAN Miniport (IP).', 'WAN Miniport (IP).' ],
	[ 'TRAFICO EN INTERFAZ  Adsl0 (fr-rr roberta_mont-router.areas-fr.net)', 'TRAFICO EN INTERFAZ', 'traffic_mibii_if', 'Adsl0', 'Adsl0' ],
	[ 'TRAFICO EN INTERFAZ   (Firewall_FR_Office.areas-fr.net)',   'TRAFICO EN INTERFAZ', 'traffic_mibii_if', '', '' ],
	[ 'TRAFICO EN INTERFAZ  TenGigabitEthernet4/0/14 (Cisco-SX350X.areas.net)', 'TRAFICO EN INTERFAZ', 'traffic_mibii_if', 'TenGigabitEthernet4/0/14', 'TenGigabitEthernet4/0/14' ],
	[ 'VM X estado (esxi.local)',                                  'ESTADO VM',    'vmware_vm_status', 'VM X estado', 'VM X estado' ],
);
foreach my $x (@c) {
	my $t = CNMControl::Instances::text($x->[0], $x->[1]);
	is($t, $x->[3], "texto de '$x->[0]'");
	my ($k) = CNMControl::Instances::key($x->[2], $t, $R);
	is($k, $x->[4], "... clave '$x->[4]'");
}
my (undef,$h) = CNMControl::Instances::key('vmware_vm_status', 'x', $R);
is($h, 0, 'subtipo sin regla: lo dice');

# Selectors
my $L = sub { [ map { +{ iid=>$_->[0], label=>"USO DE DISCO $_->[1] (h.local)" } } @_ ] };
my $sel = sub { my ($i,$s)=@_; my ($ch,$e,$w) = CNMControl::Instances::select($i, $s, 'disk_mibhost', 'USO DE DISCO', $R);
	return (join(',', map { $_->{iid} } @$ch), join(' ',@$e), join(' ',@$w)); };
my $inst = $L->([10,'/'],[2,'C:\\ Label:OS'],[3,'/boot']);
is(($sel->($inst, { all=>1 }))[0], '2,3,10', 'all: todas, por iid numerico');
is(($sel->($inst, { key=>['/boot','C:'] }))[0], '2,3', 'key');
is(($sel->($inst, { iid=>['10'] }))[0], '10', 'iid');
is(($sel->($inst, { label_like=>'^USO DE DISCO /' }))[0], '3,10', 'label_like sobre la etiqueta entera');
my @r = $sel->($inst, { key=>['D:'] });
is($r[0], '', 'clave que falta: ninguna');
like($r[1], qr/la clave 'D:' no corresponde a ninguna instancia del dispositivo \(hay: '\/', '\/boot', 'C:'\)/, '... error con las que hay');
@r = $sel->($inst, { key=>['D:','/'], missing=>'warn' });
is("$r[0]|$r[1]", '10|', 'missing warn: sin error');
like($r[2], qr/la clave 'D:' no corresponde/, '... aviso');
@r = $sel->($L->([1,'/a'],[2,'/a'],[3,'/b']), { key=>['/a','/b'] });
like($r[1], qr/la clave '\/a' corresponde a 2 instancias \(iid 1, 2\)/, 'clave ambigua: error aunque otra clave valga');
@r = $sel->([], { all=>1 });
like($r[1], qr/no tiene instancias de disk_mibhost/, 'sin instancias: error');
@r = $sel->($L->([1,'']), { key=>['x'] });
unlike($r[1], qr/hay:/, 'sin claves que ensenar: no lo dice');
my ($ch,$e,$w) = CNMControl::Instances::select($L->([1,'x']), { key=>['x'] }, 'otro_sub', 'USO DE DISCO', $R);
like(join(' ',@$w), qr/otro_sub no tiene regla de identidad: la clave es el texto entero/, 'key en un subtipo sin regla: aviso');
is(CNMControl::Instances::selector_text({ key=>['C:','/'] }), "clave 'C:', '/'", 'texto del selector');

# A rules file that is missing or broken: an error, not a silent default
my $lib = "$FindBin::Bin/../lib";
my $probe = sub { my $f=shift; my $o = `$^X -I$lib -MCNMControl::Instances -e '\$CNMControl::Instances::RULES_FILE=shift; my (undef,\$e)=CNMControl::Instances::rules(); print \$e' $f`; return $o; };
like($probe->('/nonexistent/instance-keys.json'), qr/no se puede leer \/nonexistent/, 'fichero de reglas que falta: error');
my $bad = "/tmp/ctl-rules-$$.json";
open(my $fh,'>',$bad) or die; print $fh '{"version":1,"rules":{"disk_mibhost":{"key":"(("}}}'; close $fh;
like($probe->($bad), qr/la regla de disk_mibhost no es una expresion valida/, 'regla invalida: error');
open($fh,'>',$bad) or die; print $fh '[1]'; close $fh;
like($probe->($bad), qr/no es valido/, 'fichero sin "rules": error');
unlink $bad;
# CNMControl::Engine::discover, with a fake engine: how it prepares the device and what it returns
use CNMControl::Engine;
{
	package FDBH; sub new { bless { d=>$_[1] }, $_[0] }
	sub selectrow_hashref { my ($s,$q,$a,$id)=@_; die "query: $q" if ($q !~ /^SELECT id_dev,name,domain,ip,community,version,entity FROM devices WHERE id_dev=\?$/); return $s->{d}{$id} ? { %{$s->{d}{$id}} } : undef; }
	package FSNMP; sub new { bless {}, $_[0] } sub store { $_[0]{st}=$_[1] } sub dbh { $_[0]{dbh}=$_[1] }
	package FST; sub new { bless {}, $_[0] }
	sub get_profiles_snmpv3 { my ($s,$dbh,$ids)=@_; return { $ids->[0] => { sec_name=>'u1', sec_level=>'authPriv', auth_proto=>'SHA', auth_pass=>'a', priv_proto=>'AES', priv_pass=>'p' } }; }
	package FPROV; sub new { bless { snmp=>FSNMP->new, st=>FST->new }, $_[0] } sub istore { $_[0]{st} } sub snmp { $_[0]{snmp} } sub dbh { 'DBH' }
	sub apply_metric_snmp_class2 { my ($s,$m,$d)=@_; $s->{asked}={ %$d, subtype=>$m->{subtype} };
		die "boom\n" if ($d->{ip} eq '10.9.9.9'); return undef if ($d->{ip} eq '10.0.0.9');
		return { 1=>{ label=>"USO DE DISCO / ($d->{full_name})" }, 2=>{ label=>"USO DE DISCO /var ($d->{full_name})" } }; }
}
my $P = FPROV->new;
my $D = FDBH->new({ 1=>{ id_dev=>1, name=>'h1', domain=>'local', ip=>'10.0.0.1', community=>'c', version=>2, entity=>0 },
						 2=>{ id_dev=>2, name=>'h2', domain=>'', ip=>'10.0.0.2', community=>'7', version=>3, entity=>0 },
						 3=>{ id_dev=>3, name=>'h3', domain=>'local', ip=>'10.0.0.3', community=>'c', version=>0, entity=>0 },
						 4=>{ id_dev=>4, name=>'h4', domain=>'local', ip=>'10.0.0.9', community=>'c', version=>2, entity=>0 },
						 5=>{ id_dev=>5, name=>'h5', domain=>'local', ip=>'10.9.9.9', community=>'c', version=>1, entity=>0 },
						 6=>{ id_dev=>6, name=>'h6', domain=>'local', ip=>'10.0.0.6', community=>'c', version=>2, entity=>1 } });
my $C = { dbh=>$D, provision=>sub { $P } };
my ($dh,$de) = CNMControl::Engine::discover($C, 1, 'disk_mibhost');
is(join(' | ', map { "$_=$dh->{$_}" } sort keys %{$dh||{}}), '1=USO DE DISCO / (h1.local) | 2=USO DE DISCO /var (h1.local)', 'discover: iid => etiqueta, la del motor');
is("$P->{asked}{full_name} $P->{asked}{host_ip} $P->{asked}{subtype}", 'h1.local 10.0.0.1 disk_mibhost', '... con el nombre completo y la IP, como prov_do_set_device_metric');
is(ref($P->{snmp}{st}).' '.$P->{snmp}{dbh}, 'FST DBH', '... y el objeto SNMP con su store y su conexion');
CNMControl::Engine::discover($C, 2, 'disk_mibhost');
is("$P->{asked}{full_name} $P->{asked}{sec_name} $P->{asked}{priv_proto}", 'h2 u1 AES', 'SNMPv3: el perfil de la comunidad; sin dominio, el nombre');
like((CNMControl::Engine::discover($C, 3, 'x'))[1], qr/no tiene SNMP \(version 0\)/, 'version 0: error, sin preguntar');
like((CNMControl::Engine::discover($C, 4, 'x'))[1], qr/no responde a la tabla SNMP del subtipo/, 'sin respuesta: error');
like((CNMControl::Engine::discover($C, 5, 'x'))[1], qr/error del motor al leer las instancias: boom/, 'el motor falla: error');
like((CNMControl::Engine::discover($C, 6, 'x'))[1], qr/es una entidad/, 'entidad: error');
like((CNMControl::Engine::discover($C, 9, 'x'))[1], qr/el dispositivo 9 no existe/, 'no existe: error');

done_testing();
