#####################################################################################################
# Fichero: CNMControl/MIBCheck.pm
# Description:
#	cnm-control mib check: the MIB control of CNM (PROC-CNM-cnm-control-Recetas 3.22; it replaces
#	_adjuntos/mibcheck/MIBcheck.pl v1.1 of cnm-docs). Read only: it never touches the MIB
#	directories of the appliance; a candidate MIB is tried in a copy of them, in a temporary
#	directory (mode 700) that is removed at the end, also with Ctrl-C.
#
#	  1. Audit of what there is. Of the names that the definitions use (database and Init files:
#	     cfg_monitor_snmp, the SNMP applications and the SNMP traps): the bare names that net-snmp
#	     can resolve to more than one OID (CONFLICT), the names that do not translate
#	     (NO_TRANSLATE), the modules defined in more than one file (MODULE_REPEATED), the columns
#	     of a table that the assistant asks with another OID (TABLE_COLUMN), the column cache
#	     of the assistant that no longer matches the MIB (CACHE_STALE), and the columns of a table
#	     metric with a name that is another OID (COLUMN_NAME). The crawler takes the names of a
#	     table metric from one map, column OID -> name, made with every row of cfg_monitor_snmp
#	     (crawler/bin/Crawler/SNMP.pm:4643-4679): a column named in two ways is read with one of
#	     them, and if that name is another OID it reads another column (REG-CNM-Deuda 4.198).
#	  2. Control of the directories: the resolution with the measured directories, set by hand in
#	     MIBDIRS, has to be the same as the default one. If not, the copy would not represent the
#	     appliance and the result is not valid (RED).
#	  3. With --add / --remove: name by name, the translation before and after the candidate, in
#	     both directions (name -> OID and OID -> printed name), with the SNMP module of Perl (the
#	     one of the engine) and with snmptranslate; and the columns of every table range, as the
#	     assistant asks them. Any difference is RED.
#
#	The columns of a table are the ones that core_snmp_get_columns takes (snmptranslate -Tp -OS,
#	crawler/bin/Crawler/SNMP.pm:3540) and they are asked as it does since cnm 3fec6a6: MODULE::column
#	if that name translates, the bare name if not. A column is wrong if what is asked is not the
#	OID of the column (its entry and its subidentifier): REF-CNM-Funcionamiento 4.8.
#
#	Exit code: 0 GREEN, 1 RED, 2 error (never a pass).
# Set Tab=3
#####################################################################################################
package CNMControl::MIBCheck;
use strict;
use warnings;
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use File::Basename qw(basename dirname);
use Cwd qw(abs_path);
use POSIX ();

our $CACHE_DIR = '/opt/data/cache/mib_tables';
our @INIT_DEFAULT = ('/opt/cnm/update/db/Init', '/opt/cnm-sp');
our $MIBS_PRO = '/opt/cnm-mibs-pro';

sub init_default { return @INIT_DEFAULT; }
sub _st { return (grep { -x $_ } ('/usr/local/bin/snmptranslate', map { "$_/snmptranslate" } split(/:/, $ENV{PATH} || '')))[0]; }

#----------------------------------------------------------------------------
# tokens_of($field,$value) -> the names and OID of a value of a definition
#	The separators of CNM: | between OID, & and _ in the composed names of oidn. A quoted index
#	("MSGAT") is not a name; a trap subtype in free text (with spaces) is not either.
#----------------------------------------------------------------------------
sub tokens_of {
my ($field,$value)=@_;
	my @t=();
	return @t if (! defined $value);
	# traps v1 with no MIB: 30861.5.3.6..2 -> enterprises.30861.5.3
	if ($field eq 'subtype') {
		return (".1.3.6.1.4.1.$1") if ($value =~ /^(\d+(?:\.\d+)*)\.6\.\.?\d+$/);
		return @t if ($value !~ /^\s*(?:[A-Za-z][\w-]*::)?[A-Za-z][\w-]*(?:\.\d+)*\s*$/ && $value !~ /^\s*\.?\d+(?:\.\d+)+\s*$/);
	}
	(my $v = $value) =~ s/"[^"]*"//g;
	foreach my $p (split /[|&_]/, $v) {
		while ($p =~ /((?:[A-Za-z][\w-]*::)?[A-Za-z][\w-]*(?:\.\d+)*|\.?\d+(?:\.\d+)+)/g) {
			my $x=$1;
			next if (($x =~ /^(IID|ID|INST)$/) || (length($x) < 2));
			if ($x =~ /^\d/) { next if (($field eq 'subtype') && ($x !~ /^1\.3\.6/)); $x=".$x"; }
			next if ($x =~ /^\.\d+$/);
			push @t, $x;
		}
	}
	return @t;
}

# A table range: a name with its module that does not end in a number (the assistant asks those
# with GET: crawler/bin/Crawler/SNMP.pm:2885)
sub is_table_range { my $t=shift; return (($t =~ /^[A-Za-z][\w-]*::[A-Za-z][\w-]*$/) ? 1 : 0); }

#----------------------------------------------------------------------------
# new() -> collector of names: add($origin,$field,$value,$metrics); scan_init(\@dirs)
#----------------------------------------------------------------------------
sub new { return bless { uses=>{}, metrics=>{}, bare=>{}, raw=>{}, ranges=>{}, pairs=>{}, n=>{ db=>0, init=>0, skipped=>0 } }, shift; }

# add_pair($origin,$oid,$oidn): the column OID -> name pairs of a table definition, as
# _get_oid_mapping takes them (crawler/bin/Crawler/SNMP.pm:4660-4679): the parts of oid that end
# in .IID, with the name in the same place of oidn (a numeric name is not a name)
sub add_pair {
my ($self,$origin,$oid,$oidn)=@_;
	return if ((! defined $oid) || (! defined $oidn) || ($oid !~ /IID/));
	my @o=split(/\|/,$oid,-1); my @n=split(/\|/,$oidn,-1);
	foreach my $i (0..$#o) {
		my $c=$o[$i]; next if ($c !~ s/\.IID$//); next if (! defined $n[$i]);
		(my $nm=$n[$i]) =~ s/\.IID$//; $nm =~ s/^\s+|\s+$//g; $c =~ s/^\s+|\s+$//g;
		next if (($nm eq '') || ($nm =~ /^\.?\d/) || ($c !~ /^\.?\d/));
		$c = ".$c" if ($c !~ /^\./);
		$self->{pairs}{$c}{$nm}{$origin}=1;
	}
}

# column_names($pairs, $translate) -> (\@wrong, \@shared): the names that are another OID than
# their column ([col, name, oid, origins]) and the columns with more than one name ([col, names])
sub column_names {
my ($p,$tr)=@_;
	my (@w,@s);
	foreach my $c (sort keys %$p) {
		my @nm = sort keys %{$p->{$c}};
		push @s, [ $c, join(' ',@nm) ] if (@nm > 1);
		foreach my $nm (@nm) {
			my $o = $tr->($nm); next if ((! defined $o) || ($o eq ''));
			$o = ".$o" if ($o !~ /^\./);
			push @w, [ $c, $nm, $o, join(',', sort keys %{$p->{$c}{$nm}}) ] if ($o ne $c);
		}
	}
	return (\@w,\@s);
}

sub add {
my ($self,$origin,$field,$value,$m)=@_;
	return if ((! defined $value) || ($value eq ''));
	my @t = tokens_of($field,$value);
	$self->{n}{skipped}++ if (($field eq 'subtype') && (! @t));
	foreach my $t (@t) {
		$self->{uses}{$t}{"$origin:$field"}=1;
		$self->{raw}{$t}=$value if (! exists $self->{raw}{$t});
		$self->{metrics}{$t} += $m if ((defined $m) && ($m =~ /^\d+$/));
		$self->{bare}{$t}=1 if (($t !~ /::/) && ($t !~ /^\.\d/));
		$self->{ranges}{$t}=1 if (($field eq 'myrange') && is_table_range($t));
	}
}

# The rows of the Init files of the directories (recursively): *-Init-snmp.php (oid, oidn, get_iid,
# myrange), *-Init-apps.php (myrange of the SNMP applications), *-Init-remote_alerts.php (subtype
# of the SNMP traps)
sub scan_init {
my ($self,$dirs)=@_;
	foreach my $d (@$dirs) {
		my @f=();
		my $walk; $walk = sub { my $x=shift; opendir(my $dh,$x) or return;
			foreach my $e (sort grep { ! /^\./ } readdir($dh)) { my $p="$x/$e";
				if (-d $p) { $walk->($p); } elsif ($e =~ /-Init-(snmp|apps|remote_alerts)\.php$/) { push @f, $p; } }
			closedir($dh); };
		$walk->($d);
		foreach my $f (@f) {
			open(my $fh,'<',$f) or next; my $txt=do { local $/; <$fh> }; close($fh);
			my $b=basename($f);
			# one row of each array
			foreach my $row (split(/\barray\s*\(/, $txt)) {
				my %r=(); while ($row =~ /'(\w+)'\s*=>\s*'([^']*)'/g) { $r{$1}=$2 if (! exists $r{$1}); }
				if ($b =~ /-Init-snmp\.php$/) { foreach my $c (qw(oid oidn get_iid myrange)) { if (exists $r{$c}) { $self->{n}{init}++; $self->add("init:$b",$c,$r{$c}); } }
					$self->add_pair("init:$b:".($r{subtype} || ''),$r{oid},$r{oidn}) if ((($r{cfg} || '') eq '2') || (($r{oid} || '') =~ /IID/)); }
				elsif ($b =~ /-Init-apps\.php$/) { if (exists $r{myrange} && (($r{type} || '') eq 'snmp')) { $self->{n}{init}++; $self->add("init:$b",'myrange',$r{myrange}); } }
				elsif ((($r{type} || '') eq 'snmp') && (exists $r{subtype})) { $self->{n}{init}++; $self->add("init:$b",'subtype',$r{subtype}); }
			}
		}
	}
}

#----------------------------------------------------------------------------
# worker($tokens,$ranges,$snmptranslate): in its own process, with its MIBDIRS; prints
#	V version, N nodes, T token oid printed-name, C label n module::label=oid...,
#	R range column asked oid-asked oid-of-the-column, X range reason (no columns)
#----------------------------------------------------------------------------
sub worker {
my ($tf,$rf,$st)=@_;
	$ENV{MIBS}='ALL';
	open(STDERR,'>','/dev/null');		# the warnings of net-snmp loading every MIB; a failure gives rc != 0
	require SNMP;
	SNMP::initMib(); SNMP::loadModules('ALL');
	no warnings 'once';
	print "V\t$SNMP::VERSION\n";
	my %lab; my $n=0;
	while (my ($k,$v) = each %SNMP::MIB) { $n++; next if (! defined $v->{label}); $lab{$v->{label}}{$k} = defined($v->{moduleID}) ? $v->{moduleID} : '?'; }
	print "N\t$n\n";
	my $tr = sub { my $o = SNMP::translateObj($_[0]); return (defined($o) && ($o ne '')) ? $o : undef; };
	open(my $fh,'<',$tf) or die "no puedo leer $tf\n";
	while (my $t=<$fh>) {
		chomp $t; next if ($t eq '');
		my $oid = ($t =~ /^\.\d/) ? $t : $tr->($t);
		my $back=''; if (defined $oid) { $back = SNMP::translateObj($oid,0,1); $back='' if (! defined $back); } else { $oid=''; }
		print "T\t$t\t$oid\t$back\n";
		next if ($t =~ /^\.\d/);
		(my $l=$t) =~ s/^.*:://; $l =~ s/\..*$//;
		if (exists $lab{$l}) { my @c = map { "$lab{$l}{$_}::$l=$_" } sort keys %{$lab{$l}}; print "C\t$l\t".scalar(@c)."\t".join(' ',@c)."\n"; }
	}
	close($fh);
	# The columns of the table ranges, as core_snmp_get_columns takes them: one snmptranslate -Tp
	# -OS with all the ranges that translate (it stops at the first that does not)
	my @r=(); if (open(my $rh,'<',$rf)) { while (my $x=<$rh>) { chomp $x; push @r, $x if ($x ne ''); } close($rh); }
	my @ok = grep { defined $tr->($_) } @r;
	print "X\t$_\tno se traduce\n" foreach (grep { ! defined $tr->($_) } @r);
	my %cols = _tp($st,\@ok);
	foreach my $rg (@ok) {
		my ($mod) = $rg =~ /^([A-Za-z][\w-]*)::/;
		my $c = $cols{$rg};
		if (! $c) { print "X\t$rg\tsnmptranslate -Tp no la lista\n"; next; }
		if (! @{$c->{cols}}) { print "X\t$rg\tsin columnas\n"; next; }
		foreach my $col (@{$c->{cols}}) {
			my ($label,$sub,$entry)=@$col;
			my $q = "${mod}::$label"; my $ask = defined($tr->($q)) ? $q : $label;
			my $oa = $tr->($ask); $oa = 'NO_TRANSLATE' if (! defined $oa);
			my $eo = $tr->("${mod}::$entry"); $eo = $tr->($entry) if (! defined $eo);
			my $real = defined($eo) ? "$eo.$sub" : '?';
			print "R\t$rg\t$label\t$ask\t$oa\t$real\n";
		}
	}
	exit 0;
}

# snmptranslate -Tp -OS of several ranges: range -> { cols => [ [label, subid, entry], ... ] }
sub _tp {
my ($st,$r)=@_;
	my %out=();
	return %out if (! @$r);
	my $run = sub { my @a=@_; my $pid=open(my $ph,'-|'); return () if (! defined $pid);
		if (! $pid) { open(STDERR,'>','/dev/null'); exec($st,'-Tp','-OS',@a) or POSIX::_exit(127); }
		my @l=<$ph>; close($ph); chomp(@l); return @l; };
	my $parse = sub { my ($lines,$names)=@_; my @b=(); my $cur;
		foreach my $l (@$lines) {
			# a block starts at column 0: a table (+--name(n)) or a scalar (+-- -R-- Type name(n))
			if ($l =~ /^\+--(?:\s+\S{4}\s+\S+\s+)?(\S+)\(\d+\)\s*$/) { $cur = { label=>$1, cols=>[], entry=>'' }; push @b, $cur; next; }
			next if (! $cur);
			if ($l =~ /\+--(\S+)\(\d+\)\s*$/) { $cur->{entry}=$1; next; }
			if ($l =~ /\+\-\-\s+\S{4}\s+\S+\s+(\S+)\((\d+)\)$/) { push @{$cur->{cols}}, [$1,$2,$cur->{entry}]; }
		}
		return @b; };
	my @b = $parse->([ $run->(@$r) ]);
	my $same = (@b == @$r);
	if ($same) { foreach my $i (0..$#b) { (my $l=$r->[$i]) =~ s/^.*:://; $same=0 if ($b[$i]{label} ne $l); } }
	if ($same) { $out{$r->[$_]} = $b[$_] foreach (0..$#b); return %out; }
	# One by one if the blocks do not match the ranges
	foreach my $x (@$r) { my @c = $parse->([ $run->($x) ]); $out{$x}=$c[0] if (@c == 1); }
	return %out;
}

#----------------------------------------------------------------------------
# run(%o): the control. o: names (collector), dirs, in, add, remove, out (filehandle), tty
#	-> exit code (0 GREEN, 1 RED); dies with the reason of an error (exit 2 in cnm-control)
#----------------------------------------------------------------------------
sub run {
my (%o)=@_;
	my $C = $o{names}; my $OUT = $o{out} || \*STDOUT;
	my $st = $o{snmptranslate} || _st(); die "no se encuentra snmptranslate\n" if (! $st);
	my $cache = defined($o{cache}) ? $o{cache} : $CACHE_DIR;
	my @add = @{ $o{add} || [] }; my @remove = @{ $o{remove} || [] };
	my $t0=time; my $tty=$o{tty};
	my $prog = sub { printf $tty "[mib check %4ds] %s\n", time-$t0, $_[0] if ($tty); };
	print $OUT "# cnm-control mib check\n";
	my @tok = sort keys %{$C->{uses}};
	my @rng = sort keys %{$C->{ranges}};
	printf $OUT "TOKENS\t%d (bd %d, init %d; rangos de tabla %d; traps en texto libre, sin mirar: %d)\n", scalar(@tok), $C->{n}{db}, $C->{n}{init}, scalar(@rng), $C->{n}{skipped};
	die "sin nombres: no hay nada que comprobar\n" if (! @tok);
	$prog->('inicio');
	my $tmp = tempdir('mibcheck.XXXXXX', TMPDIR=>1, CLEANUP=>1); chmod(0700,$tmp);
	my $tf="$tmp/tokens.txt"; open(my $tfh,'>',$tf) or die "$tf: $!\n"; print $tfh "$_\n" foreach (@tok); close($tfh);
	my $rf="$tmp/ranges.txt"; open(my $rfh,'>',$rf) or die "$rf: $!\n"; print $rfh "$_\n" foreach (@rng); close($rfh);
	# directories
	my $stv = `'$st' -V 2>&1`; chomp($stv);
	print $OUT "SNMPTRANSLATE\t$st\t$stv\n";
	my $dbg = `'$st' -Dinit_mib -IR -On sysDescr 2>&1`;
	my ($measured) = $dbg =~ /Seen MIBDIRS: Looking in '([^']*)'/; $measured = '' if (! defined $measured);
	print $OUT "DIRS_MEASURED\t$measured\n";
	my $dirs = $o{dirs} || $measured;
	die "no se han podido medir los directorios de MIB: usa --dirs\n" if (! $dirs);
	my @dl = grep { $_ ne '' } split(/:/,$dirs);
	print $OUT "DIRS\t$dirs\n";
	my %modfile = modules_by_file(\@dl);
	my @modrep = grep { @{$modfile{$_}} > 1 } sort keys %modfile;
	printf $OUT "MODULES\t%d en %d directorios\n", scalar(keys %modfile), scalar(@dl);
	# states
	my $state = sub { my ($md)=@_; local %ENV=%ENV; if (defined $md) { $ENV{MIBDIRS}=$md; } else { delete $ENV{MIBDIRS}; }
		my %e=(T=>{},C=>{},R=>{},X=>{});
		my $lib = dirname(dirname($INC{'CNMControl/MIBCheck.pm'}));
		open(my $ph,'-|',$^X,"-I$lib",'-MCNMControl::MIBCheck','-e','CNMControl::MIBCheck::worker(@ARGV)',$tf,$rf,$st) or die "no puedo lanzar el trabajador\n";
		while (my $l=<$ph>) { chomp($l); my @c=split(/\t/,$l,-1);
			if ($c[0] eq 'V') { $e{V}=$c[1]; } elsif ($c[0] eq 'N') { $e{N}=$c[1]; }
			elsif ($c[0] eq 'T') { $e{T}{$c[1]}="$c[2]\t$c[3]"; }
			elsif ($c[0] eq 'C') { $e{C}{$c[1]}=[$c[2],$c[3]]; }
			elsif ($c[0] eq 'R') { push @{$e{R}{$c[1]}}, [@c[2..5]]; }
			elsif ($c[0] eq 'X') { $e{X}{$c[1]}=$c[2]; } }
		close($ph);
		die "el trabajador ha fallado (rc=".($?>>8).")\n" if ($?);
		die "el trabajador no ha devuelto todos los nombres\n" if (scalar(keys %{$e{T}}) != scalar(@tok));
		return \%e; };
	my $cols_of = sub { my ($e,$r)=@_; return join(' ', map { "$_->[0]>$_->[2]" } @{ $e->{R}{$r} || [] }) . ($e->{X}{$r} ? " [$e->{X}{$r}]" : ''); };
	# default_mibdirs: only for the tests (the default resolution of a set of directories made for them)
	$prog->('estado por defecto'); my $s0 = $state->($o{default_mibdirs});
	$prog->('estado con los directorios medidos'); my $s1 = $state->(join(':',@dl));
	print $OUT "PERL_SNMP\t$s0->{V}\tnodos $s0->{N}\n";
	my $red=0; my @why=();
	my @d01 = grep { $s0->{T}{$_} ne $s1->{T}{$_} } @tok;
	my @r01 = grep { $cols_of->($s0,$_) ne $cols_of->($s1,$_) } @rng;
	if (@d01 || @r01 || ($s0->{N} != $s1->{N})) {
		$red=1; push @why, 'los directorios medidos no reproducen la resolucion por defecto';
		printf $OUT "CONTROL_DIRS\tRED\tnodos %d/%d\tdiferencias %d\tcolumnas %d\n", $s0->{N}, $s1->{N}, scalar(@d01), scalar(@r01);
		print $OUT "  DIF_DIRS\t$_\t$s0->{T}{$_}\t$s1->{T}{$_}\n" foreach (@d01[0..($#d01 < 19 ? $#d01 : 19)]);
	} else { print $OUT "CONTROL_DIRS\tok\n"; }
	my $uses = sub { my ($t)=@_; my @u = sort keys %{$C->{uses}{$t}}; my $m = $C->{metrics}{$t} || 0;
		my $x = scalar(@u)." usos, metricas $m: ".join(', ', @u[0..($#u < 4 ? $#u : 4)]); $x .= ', ...' if (@u > 5); return $x; };
	# audit
	print $OUT "\n## AUDIT\n";
	my ($nconf,$nnot,$ncol,$ncache)=(0,0,0,0); my %conf;
	foreach my $t (@tok) {
		my ($oid,$back) = split(/\t/, $s1->{T}{$t}, -1);
		if ($oid eq '') { $nnot++; print $OUT "NO_TRANSLATE\t$t\tvalor '$C->{raw}{$t}'\t".$uses->($t)."\n"; next; }
		next if (! $C->{bare}{$t});
		(my $l=$t) =~ s/\..*$//;
		my $c = $s1->{C}{$l};
		next if ((! $c) || ($c->[0] <= 1));
		$conf{$t}=1; $nconf++;
		print $OUT "CONFLICT\t$t\tgana $back ($oid)\tdefinido en $c->[0]: $c->[1]\t".$uses->($t)."\n";
	}
	print $OUT "MODULE_REPEATED\t$_\t".join(' ', @{$modfile{$_}})."\n" foreach (@modrep);
	foreach my $r (@rng) {
		foreach my $p (column_problems($s1->{R}{$r})) { $ncol++; print $OUT "TABLE_COLUMN\t$r\t$p\t".$uses->($r)."\n"; }
		my $cf = "$cache/$r";
		next if ((! -f $cf) || (! -s $cf) || (! $s1->{R}{$r}));
		open(my $ch,'<',$cf) or next; my @cc = grep { $_ ne '' } map { chomp; $_ } <$ch>; close($ch);
		my $now = join(' ', map { $_->[0] } @{$s1->{R}{$r}});
		if (join(' ',@cc) ne $now) { $ncache++; print $OUT "CACHE_STALE\t$r\t$cf\tcache: ".scalar(@cc)." columnas, MIB: ".scalar(@{$s1->{R}{$r}})." (se borra el fichero y el asistente lo rehace)\n"; }
	}
	# the names of the columns of the table metrics (REG-CNM-Deuda 4.198)
	my ($cw,$cs) = column_names($C->{pairs}, sub { my ($o) = split(/\t/, ($s1->{T}{$_[0]} // ''), -1); return $o; });
	print $OUT "COLUMN_NAME\t$_->[0]\t$_->[1] es $_->[2]\t$_->[3]\n" foreach (@$cw);
	print $OUT "COLUMN_SHARED\t$_->[0]\t$_->[1]\n" foreach (@$cs);
	printf $OUT "SUMMARY_AUDIT\tconflicts %d\tno_translate %d\tmodules_repeated %d\ttable_columns %d\tcache_stale %d\tcolumn_names %d\tcolumns_shared %d\n", $nconf, $nnot, scalar(@modrep), $ncol, $ncache, scalar(@$cw), scalar(@$cs);
	# candidate
	if (@add || @remove) {
		print $OUT "\n## CANDIDATE\n";
		my $in = $o{in};
		if (! $in) { foreach my $d (@dl) { my $r=abs_path($d); if ((defined $r) && ($r eq $MIBS_PRO)) { $in=$d; last; } } }
		die "no se sabe en que directorio anadir: usa --in\n" if (! $in);
		die "--in $in no esta en DIRS\n" if (! grep { $_ eq $in } @dl);
		print $OUT "IN\t$in\n";
		my @nd=(); my $i=0; my $kin;
		foreach my $d (@dl) {
			my $c="$tmp/d$i"; $i++; mkdir($c) or die "$c: $!\n"; push @nd, $c;
			$kin=$c if ($d eq $in);
			next if (! -d $d);
			opendir(my $dh,$d) or next;
			foreach my $f (grep { ! /^\./ && -f "$d/$_" } readdir($dh)) { copy("$d/$f","$c/$f") or die "copia $d/$f: $!\n"; }
			closedir($dh);
		}
		foreach my $q (@remove) {
			die "--remove $q no existe en $in\n" if (! -f "$kin/$q");
			unlink("$kin/$q") or die "$kin/$q: $!\n"; print $OUT "REMOVE\t$q\n";
			foreach my $m (keys %modfile) { @{$modfile{$m}} = grep { $_ ne "$in/$q" } @{$modfile{$m}}; }
		}
		foreach my $a (@add) {
			die "--add $a no existe\n" if (! -f $a);
			my $b = basename($a);
			die "--add $b: ya hay un fichero con ese nombre en $in (quitalo con --remove)\n" if (-f "$kin/$b");
			my @mods = modules_of($a);
			print $OUT "ADD\t$b\tmodulos: ".join(' ',@mods)."\n";
			die "--add $b: no define ningun modulo\n" if (! @mods);
			foreach my $m (@mods) {
				if ($modfile{$m} && @{$modfile{$m}}) { $red=1; push @why, "el modulo $m ya existe"; print $OUT "MODULE_EXISTS\t$m\t".join(' ', @{$modfile{$m}})."\n"; }
			}
			copy($a,"$kin/$b") or die "copia $a: $!\n";
		}
		$prog->('estado con la candidata'); my $s2 = $state->(join(':',@nd));
		printf $OUT "NODES\tantes %d\tdespues %d\n", $s1->{N}, $s2->{N};
		my @dif = grep { $s1->{T}{$_} ne $s2->{T}{$_} } @tok;
		foreach my $t (@dif) {
			my ($o1,$b1) = split(/\t/, $s1->{T}{$t}, -1); my ($o2,$b2) = split(/\t/, $s2->{T}{$t}, -1);
			my $k = ($o1 ne $o2) ? 'OID' : 'PRINTED_NAME';
			print $OUT "DIFFERENCE\t$k\t$t\tantes $o1 $b1\tdespues ".($o2 eq '' ? 'NO_TRANSLATE' : "$o2 $b2")."\t".$uses->($t)."\n";
		}
		if (@dif) { $red=1; push @why, scalar(@dif).' traducciones cambian (perl)'; }
		# A range that did not translate and now does: the assistant starts to detect it (the MIB of a
		# plugin that came later, REG-CNM-Deuda 4.183); it does not change what it detects today
		my @dn = grep { (($s1->{X}{$_} || '') eq 'no se traduce') && (! $s2->{X}{$_}) } @rng;
		my %dn = map { $_=>1 } @dn;
		print $OUT "COLUMNS_NEW\t$_\tse traduce con la candidata: ".$cols_of->($s2,$_)."\t".$uses->($_)."\n" foreach (@dn);
		my @dc = grep { (! $dn{$_}) && ($cols_of->($s1,$_) ne $cols_of->($s2,$_)) } @rng;
		print $OUT "COLUMNS_CHANGE\t$_\tantes ".$cols_of->($s1,$_)."\tdespues ".$cols_of->($s2,$_)."\t".$uses->($_)."\n" foreach (@dc);
		if (@dc) { $red=1; push @why, scalar(@dc).' tablas cambian de columnas o de lo que pide el asistente'; }
		# snmptranslate: the repeated bare names and the ones that change
		my %vc = map { $_=>1 } (grep({ $C->{bare}{$_} } @dif), keys %conf);
		foreach my $t (@tok) { next if (! $C->{bare}{$t}); (my $l=$t) =~ s/\..*$//; $vc{$t}=1 if ($s2->{C}{$l} && ($s2->{C}{$l}[0] > 1)); }
		my ($ic,$nc,$ndc)=(0,scalar(keys %vc),0);
		foreach my $t (sort keys %vc) {
			$ic++; $prog->("snmptranslate $ic/$nc ($t)");
			my $a0=cli($st,$o{default_mibdirs},$t); my $a1=cli($st,join(':',@dl),$t); my $a2=cli($st,join(':',@nd),$t);
			if ($a0 ne $a1) { $red=1; push @why, "CLI: los directorios no reproducen $t"; print $OUT "DIF_CLI_DIRS\t$t\t$a0\t$a1\n"; }
			if ($a1 ne $a2) { $ndc++; print $OUT "DIFFERENCE_CLI\t$t\tantes $a1\tdespues $a2\t".$uses->($t)."\n"; }
		}
		printf $OUT "CLI_CHECKED\t%d\n", $nc;
		if ($ndc) { $red=1; push @why, "$ndc traducciones cambian (snmptranslate)"; }
		printf $OUT "SUMMARY_CANDIDATE\tdifferences_perl %d\tdifferences_cli %d\tcolumns_change %d\n", scalar(@dif), $ndc, scalar(@dc);
	}
	$prog->('fin');
	print $OUT "\nVERDICT\t".($red ? 'RED' : 'GREEN').(@why ? "\t".join('; ',@why) : '')."\n";
	return $red ? 1 : 0;
}

# The columns that the assistant asks with an OID that is not the one of the column:
# [ [label, asked, oid-asked, oid-of-the-column], ... ] -> texts
sub column_problems {
my ($cols)=@_;
	return map { "$_->[0]\tpide $_->[1] ($_->[2]), la columna es $_->[3]" } grep { $_->[2] ne $_->[3] } @{ $cols || [] };
}

# The modules that a MIB file defines
sub modules_of {
my ($f)=@_;
	my @m=(); open(my $fh,'<',$f) or return @m;
	while (my $l=<$fh>) { push @m, $1 if ($l =~ /^\s*([A-Za-z][\w-]*)\s+DEFINITIONS\s*(?:[A-Z ]*)?::=\s*BEGIN/); }
	close($fh); return @m;
}
# module -> [ files that define it ]
sub modules_by_file {
my ($dl)=@_;
	my %m=();
	foreach my $d (@$dl) {
		next if (! -d $d); opendir(my $dh,$d) or next;
		foreach my $f (sort grep { ! /^\./ && -f "$d/$_" } readdir($dh)) { push @{$m{$_}}, "$d/$f" foreach (modules_of("$d/$f")); }
		closedir($dh);
	}
	return %m;
}
# snmptranslate -IR -On of a name, with those MIBDIRS
sub cli {
my ($st,$md,$t)=@_;
	local %ENV=%ENV; $ENV{MIBS}='ALL';
	if (defined $md) { $ENV{MIBDIRS}=$md; } else { delete $ENV{MIBDIRS}; }
	my $pid=open(my $ph,'-|'); die "fork\n" if (! defined $pid);
	if (! $pid) { open(STDERR,'>','/dev/null'); exec($st,'-IR','-On',$t) or POSIX::_exit(127); }
	my $o=do { local $/; <$ph> }; close($ph); my $rc=$?>>8;
	$o='' if (! defined $o); chomp($o);
	return ($rc == 0) ? $o : "rc=$rc";
}

1;
