#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# CNMControl::Limits - The limits of deleting (PROY-CNM-cnm-control-Diseno §3.17, B8 and B11)
#
#	Two files, as the profiles: the ones of the product (control/rules/limits.json, updated
#	with it) and, over them, the ones of the installation (/cfg/cnm-control/limits.json, kept
#	across updates), with only the keys that change. A file of the installation that is not
#	valid is an error, not the values of the product: deleting stops until it is fixed.
#	  max_delete.<kind>    objects of that kind deleted in one apply (0: none)
#	  backup.max_mb        the most a backup of one apply can take
#	  backup.min_free_pct  the free space left in the file system of the backup, at least
#-------------------------------------------------------------------------------------------
package CNMControl::Limits;
use strict;
use JSON;
use File::Basename qw(dirname);
use Cwd ();
use Exporter;
use vars qw(@ISA @EXPORT_OK $VERSION $PRODUCT_FILE $LOCAL_FILE);
@ISA = qw(Exporter);
@EXPORT_OK = qw(load_limits);
$VERSION='0.2';
$PRODUCT_FILE = dirname(__FILE__).'/../../rules/limits.json';
$PRODUCT_FILE = (Cwd::abs_path($PRODUCT_FILE) || $PRODUCT_FILE) if (-e $PRODUCT_FILE);		# list limits: /opt/cnm/control/rules/limits.json
$LOCAL_FILE   = '/cfg/cnm-control/limits.json';

my %KINDS = map { $_=>1 } qw(view device metric-def monitor metric alert-response device-type view-type ticket-type field);

sub _read {
my $f=shift;
	my $t = eval { local $/; open(my $fh,'<:raw',$f) or die "no se puede leer: $!\n"; <$fh> };
	return (undef, "$f: $@") if ($@);
	my $d = eval { JSON->new->decode($t) };
	return (undef, "$f: JSON no valido") if ($@ || (ref($d) ne 'HASH'));
	return ($d, undef);
}

# Checks one file and puts its values in %$l, with their source in %$src
sub _merge {
my ($d,$f,$l,$src)=@_;
	foreach my $k (sort keys %$d) {
		next if ($k eq 'comment');
		if ($k eq 'max_delete') {
			return "$f: max_delete tiene que ser un objeto" if (ref($d->{$k}) ne 'HASH');
			foreach my $t (sort keys %{$d->{$k}}) {
				return "$f: max_delete.$t: tipo desconocido (".join(', ', sort keys %KINDS).")" if (! $KINDS{$t});
				my $v = $d->{$k}{$t};
				return "$f: max_delete.$t: un entero de 0 en adelante" if (ref($v) || (! defined $v) || ($v !~ /^\d{1,6}$/));
				$l->{max_delete}{$t} = $v+0; $src->{"max_delete.$t"} = $f;
			}
		}
		elsif ($k eq 'backup') {
			return "$f: backup tiene que ser un objeto" if (ref($d->{$k}) ne 'HASH');
			foreach my $t (sort keys %{$d->{$k}}) {
				my $v = $d->{$k}{$t};
				if ($t eq 'max_mb') { return "$f: backup.max_mb: un entero de 1 en adelante" if (ref($v) || (! defined $v) || ($v !~ /^\d{1,7}$/) || ($v < 1)); }
				elsif ($t eq 'min_free_pct') { return "$f: backup.min_free_pct: un entero de 0 a 99" if (ref($v) || (! defined $v) || ($v !~ /^\d{1,2}$/)); }
				else { return "$f: backup.$t: clave desconocida (max_mb, min_free_pct)"; }
				$l->{backup}{$t} = $v+0; $src->{"backup.$t"} = $f;
			}
		}
		else { return "$f: clave desconocida '$k' (max_delete, backup)"; }
	}
	return undef;
}

#----------------------------------------------------------------------------
# load_limits() -> (\%limits, \%source, $error). A kind without a limit can delete nothing
#----------------------------------------------------------------------------
sub load_limits {
	my (%l,%src);
	my ($p,$e) = _read($PRODUCT_FILE);
	return (undef,undef,$e) if ($e);
	$e = _merge($p,$PRODUCT_FILE,\%l,\%src); return (undef,undef,$e) if ($e);
	foreach my $k (qw(max_mb min_free_pct)) { return (undef,undef,"$PRODUCT_FILE: falta backup.$k") if (! defined $l{backup}{$k}); }
	if (-e $LOCAL_FILE) {
		my ($i,$e2) = _read($LOCAL_FILE);
		return (undef,undef,"$e2: no se borra nada hasta corregirlo") if ($e2);
		$e2 = _merge($i,$LOCAL_FILE,\%l,\%src); return (undef,undef,"$e2: no se borra nada hasta corregirlo") if ($e2);
	}
	return (\%l,\%src,undef);
}

1;
