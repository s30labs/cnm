#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# Tests for ProvisionLite::Retire (shared by the provision, 4.107, and by
# support/cnm-orphan-metrics retire, PROY-CNM-Alertas-Azules point 21).
# Run: cd /opt/crawler/bin && prove -I. t/PROV_retire.t
#-------------------------------------------------------------------------------------------
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use FindBin;
use lib "$FindBin::Bin/..";
use ProvisionLite::Retire qw(retire_stamp retire_metrics);

# A store that records the updates; 'fail' makes update_db fail for those id_metric
package FakeStore;
sub new { my ($c,%o)=@_; return bless { updates=>[], fail=>$o{fail} || {} }, $c; }
sub update_db { my ($s,$dbh,$t,$data,$where)=@_; my ($id) = $where =~ /id_metric=(\d+)/;
	return undef if ($s->{fail}{$id}); push @{$s->{updates}}, [$t,$data,$where]; return 1; }
package main;

like(retire_stamp(), qr/^\d{8}-\d{6}$/, 'retire_stamp: AAAAMMDD-HHMMSS');
my @t = localtime(1764151200);
is(retire_stamp(1764151200), sprintf('%04d%02d%02d-%02d%02d%02d',$t[5]+1900,$t[4]+1,$t[3],$t[2],$t[1],$t[0]), 'retire_stamp: of a given time, local time');

my $dir = tempdir(CLEANUP=>1).'/';
mkdir "${dir}0000000001";
sub touch { open(my $fh,'>',$dir.shift) or die; print $fh 'rrd'; close($fh); }
touch('0000000001/a-STD.rrd'); touch('0000000001/b-STD.rrd'); touch('0000000001/d-STD.rrd');
my $ST='20261127-120000';
# d: the archive name is taken by a non-empty directory, so the rename fails
mkdir "${dir}0000000001/d-STD.rrd.removed-$ST"; touch("0000000001/d-STD.rrd.removed-$ST/x");

my @log;
my $store = FakeStore->new(fail=>{ 2=>1 });
my ($ok,$ko) = retire_metrics({ store=>$store, dbh=>undef, dir=>$dir, stamp=>$ST, log=>sub { push @log, [@_] },
	rows=>[ [1,'a','0000000001/a-STD.rrd'], [2,'b','0000000001/b-STD.rrd'], [3,'c','0000000001/c-STD.rrd'], [4,'d','0000000001/d-STD.rrd'], [5,'e',''] ] });
is_deeply($ok, ['a','c','e'], 'retire_metrics: retired a (RRD archived), c (no RRD), e (no file)');
is_deeply($ko, ['b','d'], 'retire_metrics: b (status not written) and d (RRD not archived) fail');
ok(-f "${dir}0000000001/a-STD.rrd.removed-$ST" && ! -e "${dir}0000000001/a-STD.rrd", 'a: RRD renamed to .removed-<stamp>');
ok(-f "${dir}0000000001/b-STD.rrd" && ! -e "${dir}0000000001/b-STD.rrd.removed-$ST", 'b: status failed, the RRD goes back to its name');
ok(-f "${dir}0000000001/d-STD.rrd", 'd: the RRD that could not be archived is untouched');
is_deeply([ map { $_->[2] } @{$store->{updates}} ], ['id_metric=1','id_metric=3','id_metric=5'], 'status written only for a, c and e (not d, whose RRD failed)');
is_deeply($store->{updates}[0][1], { status=>3, refresh=>1 }, 'status 3 and refresh 1');
is($store->{updates}[0][0], 'metrics', 'on the metrics table');
is(scalar(grep { $_->[0] eq 'warning' } @log), 2, 'two warnings logged');
is(scalar(grep { $_->[0] eq 'info' } @log), 3, 'three retirements logged');
like((grep { $_->[1] =~ /^a / } @log)[0][1], qr/RRD archivado en .*a-STD\.rrd\.removed-$ST/, 'the log says where the RRD went');

($ok,$ko) = retire_metrics({ store=>FakeStore->new(), dbh=>undef, dir=>$dir, rows=>[] });
is_deeply([$ok,$ko], [[],[]], 'retire_metrics: nothing to retire');
($ok,$ko) = retire_metrics({ store=>FakeStore->new(), dbh=>undef, dir=>$dir, rows=>undef });
is_deeply([$ok,$ko], [[],[]], 'retire_metrics: no rows');

done_testing();
