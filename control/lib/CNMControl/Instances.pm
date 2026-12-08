#####################################################################################################
# File: (CNMControl::Instances.pm)
# Description:
#	Instances of an SNMP metric with a table (cfg_monitor_snmp.cfg = 2): which ones a selector
#	asks for, by their identity, not by their iid (an iid is an index of the device: the same
#	disk or interface has another iid on another device; cnm-docs,
#	PROY-CNM-cnm-control-Diseno §4.1).
#
#	The label of an instance is "<descr of the subtype> <text of the instance> (<full_name>)"
#	(crawler/bin/ProvisionLite/disk_mibhost.pm, traffic_mibii_if.pm...). The text of the
#	instance is the label without the description and without its last "(...)": the text can
#	have parentheses of its own ("WAN Miniport (IP)."), the full name has none. Spaces are
#	collapsed ("TRAFICO EN INTERFAZ  eth0" has two) and "\\" becomes "\" (net-snmp 5.7.3
#	writes C:\\, 5.9.1 C:\; REF-CNM-Provision-de-Metricas §5.3).
#
#	The key of an instance is its text, or what the rule of its subtype takes from it
#	(rules/instance-keys.json): for disk_mibhost, the drive of a Windows disk ("C:" from
#	"C:\ Label:OS"); a mount point or a memory ("Physical memory") is the whole text.
#	Selectors (CNMControl::Kind::Metric validates them):
#	  {"all": true}            every instance of the device
#	  {"key": ["C:","/var"]}   the ones whose key is in the list
#	  {"label_like": "re"}     regular expression on the whole label, as in CNM-METRICS
#	  {"iid": ["2","3"]}       literal iids (same device, or stable indexes)
#	  "missing": "warn"        a key, iid or expression with no instance is a warning, not an error
#	A key that matches more than one instance of the device is always an error (two interfaces
#	with the same description: measured in wwcnmprd03, 11 cases, 30-nov-2026).
#	Everything here is pure.
# Set Tab=3
#####################################################################################################
package CNMControl::Instances;
$VERSION='0.11';
use strict;
use JSON;
use File::Basename qw(dirname);

our $RULES_FILE = dirname(__FILE__).'/../../rules/instance-keys.json';
my %RULES=(); my $LOADED=0; my $RULES_ERR='';

#----------------------------------------------------------------------------
# rules() -> (\%rules, $error): subtype => { re => qr// or undef }
#----------------------------------------------------------------------------
sub rules {
	return (\%RULES, $RULES_ERR) if ($LOADED);
	$LOADED=1;
	my $t = eval { local $/; open(my $fh,'<',$RULES_FILE) or die "no se puede leer $RULES_FILE\n"; <$fh> };
	if (! defined $t) { $RULES_ERR = $@; chomp $RULES_ERR; return (\%RULES, $RULES_ERR); }
	my $d = eval { JSON->new->utf8->decode($t) };		# the file is UTF-8 (0053)
	if ((ref($d) ne 'HASH') || (ref($d->{rules}) ne 'HASH')) { $RULES_ERR = "$RULES_FILE no es valido"; return (\%RULES, $RULES_ERR); }
	foreach my $s (keys %{$d->{rules}}) {
		my $r = $d->{rules}{$s};
		my $re = (ref($r) eq 'HASH' && defined $r->{key}) ? eval { qr/$r->{key}/ } : undef;
		if ((ref($r) eq 'HASH') && defined $r->{key} && ! $re) { $RULES_ERR = "$RULES_FILE: la regla de $s no es una expresion valida"; return (\%RULES, $RULES_ERR); }
		$RULES{$s} = { re=>$re };
	}
	return (\%RULES, '');
}

sub _norm { my $x=shift; $x='' if (! defined $x); $x =~ s/\s+/ /g; $x =~ s/^ //; $x =~ s/ $//; return $x; }

#----------------------------------------------------------------------------
# text($label, $descr) -> the text of the instance
#----------------------------------------------------------------------------
sub text {
my ($label,$descr)=@_;
	my $x = defined $label ? $label : '';
	$x =~ s/\s*\([^()]*\)\s*$//;
	$x = _norm($x);
	my $p = _norm($descr);
	$x = _norm(substr($x, length($p))) if (($p ne '') && (substr($x,0,length($p)) eq $p));
	$x =~ s/\\\\/\\/g;
	return $x;
}

#----------------------------------------------------------------------------
# key($subtype, $text, \%rules) -> ($key, $has_rule)
#----------------------------------------------------------------------------
sub key {
my ($subtype,$text,$rules)=@_;
	my $r = $rules->{$subtype};
	return ($text, 0) if (! $r);
	return ($1, 1) if ($r->{re} && ($text =~ $r->{re}) && defined $1);
	return ($text, 1);
}

#----------------------------------------------------------------------------
# parse_selector($h) -> (\%selector, $error): a selector as written in a state ({"all": true},
# {"key": [...]}, {"label_like": "..."} or {"iid": [...]}, and "missing"), checked and normalized.
# Used by the kinds metric and alert-response (the same text, the same rules)
#----------------------------------------------------------------------------
sub parse_selector {
my $i=shift;
	return (undef,'instances: un objeto con "all", "key", "label_like" o "iid" (y, si acaso, "missing")') if (ref($i) ne 'HASH');
	my %h = %$i;
	my $miss = delete $h{missing};
	my @k = keys %h;
	return (undef,'instances: un objeto con "all", "key", "label_like" o "iid" (y, si acaso, "missing")') if ((@k != 1) || ($k[0] !~ /^(all|key|label_like|iid)$/));
	my %sel=();
	if ($k[0] eq 'all') {
		return (undef,'instances.all tiene que ser true') if (! $h{all});
		return (undef,'instances.missing no vale con "all"') if (defined $miss);
		$sel{all}=1;
	}
	elsif ($k[0] eq 'label_like') {
		return (undef,'instances.label_like vacio') if (ref($h{label_like}) || $h{label_like} eq '');
		eval { qr/$h{label_like}/ }; return (undef,"instances.label_like no es una expresion valida") if ($@);
		$sel{label_like}=$h{label_like};
	}
	else {
		my $l = $h{$k[0]};
		return (undef,"instances.$k[0] tiene que ser una lista") if ((ref($l) ne 'ARRAY') || (! @$l));
		return (undef,"instances.$k[0]: cada elemento, un texto no vacio") if (grep { (! defined $_) || ref($_) || ($_ eq '') } @$l);
		my %u=(); $sel{$k[0]} = [ grep { !$u{$_}++ } map { "$_" } @$l ];
	}
	if (defined $miss) {
		return (undef,'instances.missing: "warn" o "error"') if (ref($miss) || ($miss !~ /^(warn|error)$/));
		$sel{missing}='warn' if ($miss eq 'warn');
	}
	return (\%sel, undef);
}

#----------------------------------------------------------------------------
# select(\@instances, $selector, $subtype, $descr, \%rules) -> (\@chosen, \@errors, \@warnings)
#   @instances: { iid, label, ... } ; @chosen: the same hashes, with "key", in iid order
#----------------------------------------------------------------------------
sub select {
my ($inst,$sel,$subtype,$descr,$rules)=@_;
my (@ch,@err,@warn);
	my $soft = (defined $sel->{missing} && ($sel->{missing} eq 'warn')) ? 1 : 0;
	my $miss = sub { if ($soft) { push @warn, $_[0]; } else { push @err, $_[0]; } };
	foreach my $i (@$inst) { ($i->{key}) = key($subtype, text($i->{label},$descr), $rules); }
	my %by_iid = map { $_->{iid} => $_ } @$inst;
	my @list = sort { _iid_cmp($a->{iid},$b->{iid}) } @$inst;
	if (! @list) { push @err, "el dispositivo no tiene instancias de $subtype"; return ([],\@err,\@warn); }
	my %pick=();
	if ($sel->{all}) { $pick{$_->{iid}}=1 foreach (@list); }
	elsif ($sel->{iid}) {
		foreach my $x (@{$sel->{iid}}) {
			if ($by_iid{$x}) { $pick{$x}=1; } else { $miss->("la instancia iid '$x' no existe en el dispositivo"); }
		}
	}
	elsif (defined $sel->{label_like}) {
		my $re = qr/$sel->{label_like}/;
		my @m = grep { $_->{label} =~ $re } @list;
		if (@m) { $pick{$_->{iid}}=1 foreach (@m); } else { $miss->("ninguna instancia casa con label_like '$sel->{label_like}'"); }
	}
	elsif ($sel->{key}) {
		my (undef,$has) = key($subtype,'',$rules);
		push @warn, "$subtype no tiene regla de identidad: la clave es el texto entero de la instancia" if (! $has);
		my %k=(); push @{$k{$_->{key}}}, $_ foreach (@list);
		foreach my $x (@{$sel->{key}}) {
			my $m = $k{$x} || [];
			if (! @$m) { $miss->("la clave '$x' no corresponde a ninguna instancia del dispositivo".(_hint(\%k))); }
			elsif (@$m > 1) { push @err, "la clave '$x' corresponde a ".scalar(@$m)." instancias (iid ".join(', ', map { $_->{iid} } @$m)."): afinar con label_like o con iid"; }
			else { $pick{$m->[0]{iid}}=1; }
		}
	}
	@ch = grep { $pick{$_->{iid}} } @list;
	return (\@ch,\@err,\@warn);
}

# A few keys of the device, so that a wrong key shows what is there
sub _hint {
my $k=shift;
	my @k = sort grep { $_ ne '' } keys %$k;
	return '' if (! @k);
	return ' (hay: '.join(', ', map { "'$_'" } @k[0 .. ($#k < 7 ? $#k : 7)]).(@k > 8 ? ', ...' : '').')';
}

sub _iid_cmp { my ($a,$b)=@_; return (($a =~ /^\d+$/) && ($b =~ /^\d+$/)) ? ($a <=> $b) : ($a cmp $b); }

#----------------------------------------------------------------------------
# selector_text($sel) -> how the plan shows it
#----------------------------------------------------------------------------
sub selector_text {
my $s=shift;
	return 'todas' if ($s->{all});
	return 'clave '.join(', ', map { "'$_'" } @{$s->{key}}) if ($s->{key});
	return 'iid '.join(', ', @{$s->{iid}}) if ($s->{iid});
	return "label_like '$s->{label_like}'";
}

1;
