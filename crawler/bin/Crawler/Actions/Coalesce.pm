#####################################################################################################
# Fichero: (Crawler::Actions::Coalesce.pm)
# Descripcion:
#	Agrupar en actionsd las provisiones repetidas (REG-CNM-Deuda 4.145; PROY-CNM-Provision-
#	Concurrente, apartado 3.2, solucion S2).
#
#	La consola escribe la plantilla antes de encolar la provision. Cuando actionsd toma una
#	provision en modo 0, los cambios de las que esperan detras con los mismos parametros ya
#	estan en la plantilla: basta con ejecutar una. Este modulo solo decide que se agrupa; la
#	base de datos la toca Crawler::Actions::coalesce_setmetric.
#
#	Reglas (decididas el 1-dic-2026, J1 a J3):
#	- solo task=setmetric en modo 0: sin init o con init=0, y sin mas claves que id_dev,
#	  fast, cid e init. id_dev, una lista de enteros. Ninguna clave repetida;
#	- se agrupan las que tienen la misma clave: los parametros normalizados (claves en orden)
#	  y ademas action, cmd, format e id_proxy. id_dev se normaliza como conjunto (ordenado y
#	  sin repetidos): la provision hace "id_dev in (...)", asi que 1,2 y 2,1 son la misma orden;
#	- se ejecuta la mas antigua (menor id_qactions); las demas quedan agrupadas en ella.
#	Quien llama solo pasa acciones que esperan (status=0 y fecha de inicio cumplida): nunca se
#	agrupa con una que ya esta en curso.
# Set Tab=3
#####################################################################################################
package Crawler::Actions::Coalesce;
$VERSION='1.00';
use strict;
require Exporter;
our @ISA = qw(Exporter);
our @EXPORT_OK = qw(coalesce_key coalesce_plan);

my %ALLOWED = map { $_ => 1 } qw(id_dev fast cid init);

#----------------------------------------------------------------------------
# coalesce_key(\%row) -> clave, o undef si la accion no se agrupa
# %row: task, action, cmd, format, id_proxy, params
#----------------------------------------------------------------------------
sub coalesce_key {
my ($r)=@_;

	return undef if ((! defined $r->{'task'}) || ($r->{'task'} ne 'setmetric'));
	my $params = $r->{'params'};
	return undef if ((! defined $params) || ($params =~ /^\s*$/));

	my %p=();
	foreach my $kv (split(/;/,$params,-1)) {
		next if ($kv eq '');
		return undef if ($kv !~ /^(\w+)=([^=;]*)$/);
		my ($k,$v)=($1,$2);
		return undef if (! $ALLOWED{$k});
		return undef if (exists $p{$k});
		$p{$k}=$v;
	}
	return undef if ((! defined $p{'id_dev'}) || ($p{'id_dev'} !~ /^\d+(,\d+)*$/));
	return undef if ((exists $p{'init'}) && ($p{'init'} ne '0'));

	# id_dev como conjunto: la provision lo usa en "id_dev in (...)" (ProvisionLite.pm,
	# prov_do_set_device_metric), donde el orden y los repetidos no cuentan
	my %seen=();
	$p{'id_dev'} = join(',', grep { ! $seen{$_}++ } sort { $a <=> $b } map { 0+$_ } split(/,/,$p{'id_dev'}));

	my @k = map { "$_=$p{$_}" } sort keys %p;
	my @f = map { (defined $r->{$_}) ? $r->{$_} : '' } qw(task action cmd format id_proxy);
	return join("\x1f", @f, @k);
}

#----------------------------------------------------------------------------
# coalesce_plan(\@rows) -> [ { keep=>id, merged=>[id,...] }, ... ]
# @rows: acciones que esperan, cada una con id_qactions y los campos de coalesce_key.
# Solo devuelve los grupos de dos o mas. Se queda la de menor id_qactions.
#----------------------------------------------------------------------------
sub coalesce_plan {
my ($rows)=@_;

	my %g=();
	my @order=();
	foreach my $r (sort { $a->{'id_qactions'} <=> $b->{'id_qactions'} } @$rows) {
		next if ((! defined $r->{'id_qactions'}) || ($r->{'id_qactions'} !~ /^\d+$/));
		my $k = coalesce_key($r);
		next if (! defined $k);
		push @order, $k if (! exists $g{$k});
		push @{$g{$k}}, $r->{'id_qactions'};
	}
	my @plan=();
	foreach my $k (@order) {
		my @ids = @{$g{$k}};
		next if (scalar(@ids) < 2);
		my $keep = shift @ids;
		push @plan, { 'keep'=>$keep, 'merged'=>\@ids };
	}
	return \@plan;
}

1;
__END__
