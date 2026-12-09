#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Static test of bin/cnm-control: every option the script reads as $o{NAME} must be the
# first name of its spec in GetOptionsFromArray, because Getopt::Long stores an option
# under its first name ('o|output=s' stores $o{o}, not $o{output}: measured with -o in
# cnm-11-8-test, 30-nov-2026, the file was not written).
#
#   cd /opt/cnm/control && perl t/CTL_cli.t
#------------------------------------------------------------------------------
use FindBin;
use strict;
use Test::More;

my $f = "$FindBin::Bin/../bin/cnm-control";
open(my $fh,'<',$f) or die "$f: $!"; my $src = do { local $/; <$fh> }; close $fh;
my ($spec) = $src =~ /GetOptionsFromArray\(\\\@ARGS,\s*\\%o,\s*(.+?)\)\s*\n/;
ok($spec, 'la especificacion de opciones');
my %first = map { my $x=$_; $x =~ s/^'|'$//g; $x =~ s/[=!:+].*$//; (split(/\|/,$x))[0] => 1 } split(/\s*,\s*/, $spec);
my %used = map { $_ => 1 } ($src =~ /\$o\{'?([\w\-]+)'?\}/g);
ok(scalar(keys %used) > 5, 'las opciones que lee el programa');
foreach my $u (sort keys %used) { ok($first{$u}, "\$o{$u}: es el primer nombre de su opcion"); }
# umask(077) before anything is written (runs, copies of deletes): measured 0666 under actionsd
my ($pre) = $src =~ /^(.*?)GetOptionsFromArray\(/s;
like($pre, qr/^umask\(077\);$/m, 'umask(077) antes de leer las opciones y de escribir nada');
done_testing();
