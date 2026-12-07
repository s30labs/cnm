#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# CNMControl::SavedPlan - Saved plans: plan --save, apply --plan ID, list plans
#
#	Design and decisions G1, G2, G4 and G5: cnm-docs, PROY-CNM-cnm-control-Diseno, 5.1 and 9.
#	- A plan is saved in state/plans/<id>.json of the tool (directory 0700, file 0600), with
#	  an identifier; there is no free path.
#	- It expires by time (24 hours by default) and by content: the plan computed again
#	  must have the same fingerprint (plan_hash) as the saved one.
#	- It is deleted when the apply starts writing, and, once expired, when any plan or
#	  apply starts.
#	- The SNMP community is not saved in any form, not even as a fingerprint: the actions
#	  are the public ones (public_actions) and input_hash is computed on a copy of the state
#	  where every snmp.community is '****'.
#	Every function is pure or works on the directory it is given, so it can be tested
#	without a database (t/CTL_saved_plan.t).
#-------------------------------------------------------------------------------------------
package CNMControl::SavedPlan;
use strict;
use Exporter;
use JSON;
use CNMControl::Text qw(json_bytes decode_bytes);
use Digest::SHA qw(sha256_hex);
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
use POSIX qw(strftime);
use vars qw(@ISA @EXPORT_OK $VERSION);
@ISA = qw(Exporter);
@EXPORT_OK = qw(public_actions masked_state input_hash plan_hash new_id valid_id plans_dir
				save_plan load_plan check_plan compare_plan remove_plan purge_expired list_plans
				MAX_AGE_DEFAULT MAX_AGE_MIN MAX_AGE_MAX);
$VERSION='0.10';

use constant FORMAT          => 'cnm-control-plan';
use constant FORMAT_VERSION  => 1;
use constant MAX_AGE_DEFAULT => 24;		# hours (decision G2)
use constant MAX_AGE_MIN     => 1;
use constant MAX_AGE_MAX     => 168;
use constant MASK            => '****';

my $JSON = JSON->new->canonical(1);

#----------------------------------------------------------------------------
# public_actions(\%plan) -> [ actions ] as they are written (--json, plan.json, result.json,
# saved plan): without the resource, and without the value of the SNMP community, before or
# after. The community is only in the resource of a device (create) and in changes.community
# (update): CNMControl::Kind::Device.
#----------------------------------------------------------------------------
sub public_actions {
my $p=shift;
	return [ map { my %a=%$_; delete $a{resource};
						if ($a{changes} && $a{changes}{community}) { $a{changes} = { %{$a{changes}}, community=>[MASK,MASK] }; }
						\%a } @{$p->{actions}} ];
}

#----------------------------------------------------------------------------
# masked_state($state) -> a copy of the state where every snmp.community is '****' and the
# keys that start with '_' (added by cnm-control, such as _origin) are removed. The original
# is not changed.
#----------------------------------------------------------------------------
sub masked_state {
my $d=shift;
	my $c = $JSON->decode($JSON->encode($d));		# deep copy
	_mask($c);
	return $c;
}
sub _mask {
my $x=shift;
	if (ref($x) eq 'HASH') {
		delete $x->{$_} foreach (grep { /^_/ } keys %$x);
		if ((ref($x->{snmp}) eq 'HASH') && (exists $x->{snmp}{community})) { $x->{snmp}{community}=MASK; }
		_mask($x->{$_}) foreach (keys %$x);
	}
	elsif (ref($x) eq 'ARRAY') { _mask($_) foreach (@$x); }
}

#----------------------------------------------------------------------------
# input_hash($state) -> SHA-256 of the masked state, in canonical JSON
# plan_hash(\@actions,\@warnings) -> SHA-256 of the public actions and the warnings
#----------------------------------------------------------------------------
# In UTF-8 bytes (0053): sha256_hex dies with a character over 255 ('€', '–')
sub input_hash { my $d=shift; return sha256_hex(json_bytes(masked_state($d))); }
sub plan_hash  { my ($a,$w)=@_; return sha256_hex(json_bytes({ actions=>$a, warnings=>($w || []) })); }

#----------------------------------------------------------------------------
# new_id($now) -> AAAAMMDD-HHMMSS-xxxxxx (six random hexadecimal characters)
# valid_id($id) -> 1 if it has that form (and so it cannot be a path)
#----------------------------------------------------------------------------
sub new_id {
my $now=shift;
	my $r='';
	if (open(my $fh,'<','/dev/urandom')) { my $b=''; read($fh,$b,3); close($fh); $r=unpack('H*',$b) if (length($b)==3); }
	$r = sprintf('%06x', int(rand(0x1000000))) if (length($r) != 6);
	return strftime('%Y%m%d-%H%M%S', localtime($now)).'-'.$r;
}
sub valid_id { my $id=shift; return ((defined $id) && ($id =~ /^\d{8}-\d{6}-[0-9a-f]{6}\z/)) ? 1 : 0; }

#----------------------------------------------------------------------------
# plans_dir($state_dir,$create) -> ($dir, error). $state_dir is the state directory of the
# tool (SupportDir::support_dir). The directory plans/ must be a real directory (not a
# link), of this user and with no permission for group or others; with $create it is
# created with mode 0700. Without $create and if it does not exist: ($dir, '') and the
# caller does nothing.
#----------------------------------------------------------------------------
sub plans_dir {
my ($state,$create)=@_;
	my $d = "$state/plans";
	if (! -e $d) {
		return ($d,'') if (! $create);
		mkdir($d,0700) or return (undef, "no se puede crear $d: $!");
	}
	my @s = lstat($d);
	return (undef, "$d no es un directorio") if ((! @s) || (-l _) || (! -d _));
	return (undef, "$d no es de este usuario (uid $<)") if ($s[4] != $<);
	return (undef, sprintf("%s tiene permisos %04o: tiene que ser 0700", $d, $s[2] & 07777)) if ($s[2] & 077);
	return ($d,'');
}

#----------------------------------------------------------------------------
# save_plan($dir,\%rec) -> (path, error). Writes <id>.json with mode 0600: a temporary
# name created with O_EXCL (never through a link) and rename.
#----------------------------------------------------------------------------
sub save_plan {
my ($dir,$rec)=@_;
	return (undef, "identificador no valido") if (! valid_id($rec->{id}));
	my $f = "$dir/$rec->{id}.json";
	return (undef, "ya existe $f") if (-e $f || -l $f);
	my $tmp = "$f.tmp$$";
	my $old = umask(077);
	my $ok = sysopen(my $fh, $tmp, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600);
	umask($old);
	return (undef, "no se puede escribir $tmp: $!") if (! $ok);
	my $t = json_bytes($rec,1);		# UTF-8 (0053)
	if ((! print $fh $t) || (! close($fh))) { my $e=$!; unlink($tmp); return (undef, "no se puede escribir $tmp: $e"); }
	if (! rename($tmp,$f)) { my $e=$!; unlink($tmp); return (undef, "no se puede escribir $f: $e"); }
	return ($f,'');
}

#----------------------------------------------------------------------------
# load_plan($dir,$id) -> (\%rec, error)
#----------------------------------------------------------------------------
sub load_plan {
my ($dir,$id)=@_;
	return (undef, "identificador de plan no valido '".(defined $id ? $id : '')."' (AAAAMMDD-HHMMSS-xxxxxx: cnm-control list plans)") if (! valid_id($id));
	my $f = "$dir/$id.json";
	return (undef, "no hay plan $id (cnm-control list plans): se ha aplicado ya, ha caducado o no se ha guardado") if ((! -e $f) && (! -l $f));
	return (undef, "$f no es un fichero") if ((-l $f) || (! -f $f));
	open(my $fh,'<:raw',$f) or return (undef, "no se puede leer $f: $!");
	my $t = do { local $/; <$fh> }; close($fh);
	my $r = eval { JSON->new->decode(decode_bytes($t)) };		# also a plan written before 0053 (Latin-1)
	return (undef, "$f: no es un plan guardado (JSON no valido)") if ((! $r) || (ref($r) ne 'HASH'));
	return (undef, "$f: no es un plan guardado de version ".FORMAT_VERSION)
		if ((! defined $r->{format}) || ($r->{format} ne FORMAT) || (! defined $r->{version}) || ($r->{version} ne FORMAT_VERSION));
	foreach my $k (qw(id tool_version host cid created expires input_hash plan_hash)) {
		return (undef, "$f: falta '$k'") if ((! defined $r->{$k}) || (ref($r->{$k})));
	}
	return (undef, "$f: el identificador no es el del fichero") if ($r->{id} ne $id);
	return (undef, "$f: created y expires tienen que ser numeros") if (($r->{created} !~ /^\d+\z/) || ($r->{expires} !~ /^\d+\z/));
	return (undef, "$f: faltan las acciones") if (ref($r->{actions}) ne 'ARRAY');
	return ($r,'');
}

#----------------------------------------------------------------------------
# check_plan(\%rec, %now) -> error or ''. %now: tool_version, host, cid, now, input_hash.
# In this order: version of the tool, appliance, cid, time, input. Each error says what
# differs; none shows the content of the input.
#----------------------------------------------------------------------------
sub check_plan {
my ($r,%n)=@_;
	return "el plan es de cnm-control $r->{tool_version} y este es $n{tool_version}: hay que calcularlo otra vez" if ($r->{tool_version} ne $n{tool_version});
	return "el plan es del equipo $r->{host} y este es $n{host}" if ($r->{host} ne $n{host});
	return "el plan es del cid $r->{cid} y se ha pedido $n{cid}" if ($r->{cid} ne $n{cid});
	return "el plan tiene fecha futura (".when($r->{created})."): revisar la hora del equipo" if ($r->{created} > $n{now});
	return "el plan ha caducado (".when($r->{expires})."): hay que calcularlo otra vez" if ($n{now} >= $r->{expires});
	return "la ENTRADA no es la del plan (otro fichero, otro contenido u otros --set): hay que dar la misma" if ($r->{input_hash} ne $n{input_hash});
	return '';
}
sub when { my $t=shift; return strftime('%d-%m-%Y %H:%M', localtime($t)); }

#----------------------------------------------------------------------------
# compare_plan(\%rec, \@actions_now, \@warnings_now) -> [ lines ]: empty if the plan
# computed now has the fingerprint of the saved one; if not, the actions and warnings that
# were in the saved plan and are no longer ('- ') and the new ones ('+ ').
#----------------------------------------------------------------------------
sub compare_plan {
my ($r,$a,$w)=@_;
	return [] if (plan_hash($a,$w) eq $r->{plan_hash});
	my @old = ((map { _line($_) } @{$r->{actions}}), (map { "AVISO $_" } @{$r->{warnings}||[]}));
	my @new = ((map { _line($_) } @$a), (map { "AVISO $_" } @{$w||[]}));
	my %o=(); $o{$_}++ foreach (@old);
	my %n=(); $n{$_}++ foreach (@new);
	my @d = ((map { "- $_" } grep { ! $n{$_} } @old), (map { "+ $_" } grep { ! $o{$_} } @new));
	# Same lines and a different fingerprint: something not shown changed (an attribute of an action)
	push @d, '(las acciones tienen el mismo texto, pero otros datos han cambiado)' if (! @d);
	return \@d;
}
sub _line { my $x=shift; return "$x->{kind} $x->{op}: ".(defined $x->{text} ? $x->{text} : $JSON->encode($x)); }

#----------------------------------------------------------------------------
# remove_plan($dir,$id) -> error or ''
#----------------------------------------------------------------------------
sub remove_plan {
my ($dir,$id)=@_;
	return "identificador no valido" if (! valid_id($id));
	my $f = "$dir/$id.json";
	unlink($f) or return "no se puede borrar $f: $!";
	return '';
}

#----------------------------------------------------------------------------
# purge_expired($dir,$now) -> ([ ids removed ], [ errors ]). Only files <id>.json (and the
# temporary files of a save that did not end, older than one day); a file that cannot be
# read is not removed (it is listed by list_plans as not valid).
#----------------------------------------------------------------------------
sub purge_expired {
my ($dir,$now)=@_;
	my (@done,@err);
	opendir(my $dh,$dir) or return ([], [ "no se puede leer $dir: $!" ]);
	my @f = readdir($dh); closedir($dh);
	foreach my $n (sort @f) {
		if ($n =~ /^(\d{8}-\d{6}-[0-9a-f]{6})\.json\z/) {
			my $id=$1;
			my ($r,$e) = load_plan($dir,$id);
			next if ($e);
			next if ($now < $r->{expires});
			my $x = remove_plan($dir,$id);
			if ($x) { push @err, $x; } else { push @done, $id; }
		}
		elsif ($n =~ /^\d{8}-\d{6}-[0-9a-f]{6}\.json\.tmp\d+\z/) {
			my @s = lstat("$dir/$n");
			next if ((! @s) || (-l _) || (! -f _) || ($s[9] > $now - 86400));
			unlink("$dir/$n") or push @err, "no se puede borrar $dir/$n: $!";
		}
	}
	return (\@done,\@err);
}

#----------------------------------------------------------------------------
# list_plans($dir) -> [ { id, created, expires, origin, cid, actions, error } ], oldest first
#----------------------------------------------------------------------------
sub list_plans {
my $dir=shift;
	my @l=();
	opendir(my $dh,$dir) or return [];
	my @f = sort grep { /^\d{8}-\d{6}-[0-9a-f]{6}\.json\z/ } readdir($dh); closedir($dh);
	foreach my $n (@f) {
		(my $id=$n) =~ s/\.json\z//;
		my ($r,$e) = load_plan($dir,$id);
		if ($e) { push @l, { id=>$id, error=>$e }; next; }
		push @l, { id=>$id, created=>$r->{created}, expires=>$r->{expires}, origin=>$r->{origin}, cid=>$r->{cid}, actions=>scalar(@{$r->{actions}}) };
	}
	return \@l;
}

1;
