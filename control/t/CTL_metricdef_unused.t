#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of retiring a metric of one's own from every device (20261209-cnmcontrol-0001;
# PROY-CNM-cnm-control-Diseno §3.17, B7 and E1 to E9 of 10-dic-2026):
# { "kind": "metric-def", "type": "xagent", "subtype": "custom_...", "description": "...", "state": "unused" }.
# The metrics (CNMControl::MetricDelete): status=3, out of views (and their counter), alerts,
# history, alerts_read, metric2agent/latency, the work tables, the rows in the avisos; the RRD
# renamed, compressed in the copy, read again and removed; the rows of the subtype in the
# templates. The definition, its monitors and its avisos stay. The copy puts it all back
# (db.sql here applied to a copy of the tables; the RRD with restaurar-rrd.sh, in sh).
# "absent" (20261209-cnmcontrol-0002, F1 to F4 of 11-dic-2026): also the definition, its
# documentation, its monitors and its avisos.
#
#   cd /opt/cnm/control && perl t/CTL_metricdef_unused.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Storable;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(validate_state make_plan apply_plan);
use CNMControl::Kind::MetricDef;
use CNMControl::Kind::Metric;
use CNMControl::Kind::AlertResponse;
use CNMControl::MetricDelete;

#--- A database of the tables the retirement touches ---------------------------------
package FakeMU;
my %PK = (metrics=>'id_metric', cfg_views2metrics=>'id_v2m', alerts=>'id_alert', alerts_store=>'id_alert', alerts_read=>'id_ar',
			 metric2agent=>'id_metric', metric2latency=>'id_metric', cfg_notification2device=>'id_n2d', prov_template_metrics=>'id_template_metric',
			 prov_template_metrics2iid=>'id_tm2iid', 'cnm.work_xagent'=>'id_w', 'cnm.work_latency'=>'id_w', cfg_views=>'id_cfg_view',
			 cfg_notifications=>'id_cfg_notification', cfg_notification2transport=>'id_n2t', notifications=>'id_notification', alert_type=>'monitor', tips=>'id_tip',
			 cfg_monitor_param=>'id_cfg_monitor_param', cfg_monitor_agent=>'subtype', cfg_monitor=>'monitor');
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub quote { my ($s,$v)=@_; $v =~ s/'/''/g; return "'$v'"; }
sub _r { my ($t,$tb)=@_; return $t->{$tb} ||= []; }
# The conditions the code writes, on a row
sub _match {
my ($row,$w,$b)=@_;		# $b: arrayref of binds, consumed
	if ($w =~ /^(.*) AND id_cfg_notification NOT IN \(([\d,]+)\)$/) { my ($w0,$l)=($1,$2); my %x=map{$_=>1} split(/,/,$l); return 0 if ($x{$row->{id_cfg_notification} // ''}); $w = $w0; }
	$w =~ s/^\((.*)\)$/$1/ if ($w =~ /^\(\(/);
	if ($w =~ /^\(id_device=\? AND mname=\?\)( OR \(id_device=\? AND mname=\?\))*$/) {
		my @p = @$b; while (@p) { my ($d,$m)=splice(@p,0,2); return 1 if (($row->{id_device} // '') eq $d && ($row->{mname} // '') eq $m); } return 0;
	}
	return ($row->{$1} // '') eq $b->[0] if ($w =~ /^(\w+)=\?$/);
	return (($row->{$1} // '') eq $b->[0]) && (($row->{$2} // '') eq $3) if ($w =~ /^(\w+)=\? AND (\w+)='([^']*)'$/);
	return (($row->{$1} // '') eq $b->[0]) && (($row->{$2} // '') eq $3) if ($w =~ /^(\w+)=\? AND (\w+)=(\d+)$/);
	if ($w =~ /^(\w+) IN \(([\d,]+)\)$/) { my ($c,$l)=($1,$2); my %i=map{$_=>1} split(/,/,$l); return $i{$row->{$c} // ''} ? 1 : 0; }
	if ($w =~ /^(\w+) IN \(([?,]+)\)$/) { my %i=map{$_=>1} @$b; return $i{$row->{$1} // ''} ? 1 : 0; }
	if ($w eq "subtype='custom_aaaa'" || $w =~ /^subtype='([^']*)'$/) { (my $v = $w) =~ s/^subtype='|'$//g; return $row->{subtype} eq $v; }
	die "condition not simulated: $w";
}
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my $slice = $attr && $attr->{Slice}; my @r;
	if ($q =~ /^SELECT id_metric FROM metrics WHERE type='(latency|xagent)' AND (name|subtype)=\? AND status<>3 ORDER BY id_metric( FOR UPDATE)?$/) {
		my ($ty,$c)=($1,$2); @r = map { [ $_->{id_metric} ] } sort { $a->{id_metric} <=> $b->{id_metric} } grep { $_->{type} eq $ty && $_->{$c} eq $b[0] && $_->{status} != 3 } @{$t->{metrics}}; }
	elsif ($q =~ /^SELECT id_template_metric(,id_dev)? FROM prov_template_metrics WHERE subtype=\? ORDER BY id_template_metric( FOR UPDATE)?$/) {
		my $two=$1; @r = map { $two ? [ $_->{id_template_metric}, $_->{id_dev} ] : [ $_->{id_template_metric} ] } sort { $a->{id_template_metric} <=> $b->{id_template_metric} } grep { $_->{subtype} eq $b[0] } @{$t->{prov_template_metrics}}; }
	elsif ($q =~ /^SELECT m\.id_metric,m\.id_dev,m\.name,m\.type,m\.subtype,m\.file,m\.label,m\.watch,m\.iid,CONCAT\(d\.name,'\.',d\.domain\) AS device FROM metrics m LEFT JOIN devices d ON d\.id_dev=m\.id_dev WHERE m\.id_metric IN \([?,]+\) ORDER BY m\.id_dev,m\.name$/) {
		my %i=map{$_=>1} @b;
		foreach my $m (sort { $a->{id_dev} <=> $b->{id_dev} || $a->{name} cmp $b->{name} } grep { $i{$_->{id_metric}} } @{$t->{metrics}}) {
			my ($d) = grep { $_->{id_dev} == $m->{id_dev} } @{$t->{devices}};
			push @r, { (map { ($_ => $m->{$_}) } qw(id_metric id_dev name type subtype file label watch iid)), device=>($d ? "$d->{name}.$d->{domain}" : undef) };
		} }
	elsif ($q =~ /^SELECT DISTINCT id_cfg_view FROM cfg_views2metrics WHERE id_metric IN \([?,]+\) ORDER BY id_cfg_view$/) {
		my %i=map{$_=>1} @b; my %v; $v{$_->{id_cfg_view}}=1 foreach (grep { $i{$_->{id_metric}} } @{$t->{cfg_views2metrics}}); @r = map { [ $_ ] } sort { $a <=> $b } keys %v; }
	elsif ($q =~ /^SELECT n\.id_cfg_notification,COUNT\(\*\) FROM cfg_notification2device n WHERE (.*) GROUP BY n\.id_cfg_notification ORDER BY n\.id_cfg_notification$/) {
		(my $w=$1) =~ s/n\.//g; my %n; $n{$_->{id_cfg_notification}}++ foreach (grep { _match($_,$w,[@b]) } @{$t->{cfg_notification2device}}); @r = map { [ $_, $n{$_} ] } sort { $a <=> $b } keys %n; }
	elsif ($q =~ /^SELECT \* FROM ([\w.]+) WHERE (.*)$/) { my ($tb,$w)=($1,$2); @r = map { +{ %$_ } } grep { _match($_,$w,[@b]) } @{_r($t,$tb)}; }
	# list metric-defs
	elsif ($q =~ /^SELECT monitor,subtype,description FROM cfg_monitor WHERE custom=1( AND \(monitor LIKE \? OR description LIKE \?\))? ORDER BY description,monitor$/) {
		my $f = defined $1 ? $b[0] : undef; (my $p = $f // '') =~ s/^%|%$//g;
		@r = map { [ $_->{monitor}, $_->{subtype}, $_->{description} ] } sort { $a->{description} cmp $b->{description} } grep { $_->{custom} == 1 && ((! defined $f) || index(lc "$_->{monitor} $_->{description}", lc $p) >= 0) } @{$t->{cfg_monitor}}; }
	elsif ($q =~ /^SELECT subtype,script,description FROM cfg_monitor_agent WHERE custom=1( AND \(subtype LIKE \? OR description LIKE \?\))? ORDER BY description,subtype$/) {
		my $f = defined $1 ? $b[0] : undef; (my $p = $f // '') =~ s/^%|%$//g;
		@r = map { [ $_->{subtype}, $_->{script}, $_->{description} ] } sort { $a->{description} cmp $b->{description} } grep { $_->{custom} == 1 && ((! defined $f) || index(lc "$_->{subtype} $_->{description}", lc $p) >= 0) } @{$t->{cfg_monitor_agent}}; }
	elsif ($q =~ /^SELECT type,IF\(type='latency',name,subtype\) AS d,COUNT\(\*\),COUNT\(DISTINCT id_dev\) FROM metrics WHERE type IN \('latency','xagent'\) AND status<>3 GROUP BY type,d$/) {
		my (%n,%d); foreach (grep { $_->{status} != 3 } @{$t->{metrics}}) { my $k = "$_->{type}|".($_->{type} eq 'latency' ? $_->{name} : $_->{subtype}); $n{$k}++; $d{$k}{$_->{id_dev}}=1; }
		@r = map { [ split(/\|/,$_), $n{$_}, scalar keys %{$d{$_}} ] } sort keys %n; }
	elsif ($q =~ /^SELECT ([\w,]+) FROM (\w+) WHERE id_cfg_notification IN \([?,]+\)( ORDER BY [\w,]+)?$/) { my ($cl,$tb)=($1,$2); my %i=map{$_=>1} @b;
		@r = map { my $x=$_; +{ map { ($_ => $x->{$_}) } split(/,/,$cl) } } grep { $i{$_->{id_cfg_notification}} } @{_r($t,$tb)}; @r = map { [ @{$_}{split(/,/,$cl)} ] } @r if (! $slice); }
	# absent: its monitors (and what Monitor::_delete_read reads), its own avisos
	elsif ($q =~ /^SELECT monitor FROM alert_type WHERE mname=\? ORDER BY monitor( FOR UPDATE)?$/) { @r = map { [ $_->{monitor} ] } sort { $a->{monitor} cmp $b->{monitor} } grep { $_->{mname} eq $b[0] } @{_r($t,'alert_type')}; }
	elsif ($q =~ /^SELECT id_alert_type,monitor,cause,mname FROM alert_type WHERE monitor IN \([?,]+\)$/) { my %i=map{$_=>1} @b; @r = map { my $a=$_; +{ map { ($_ => $a->{$_}) } qw(id_alert_type monitor cause mname) } } grep { $i{$_->{monitor}} } @{_r($t,'alert_type')}; }
	elsif ($q =~ /^SELECT watch,id_metric,id_dev FROM metrics WHERE watch IN /) { my %i=map{$_=>1} @b; @r = map { [ $_->{watch}, $_->{id_metric}, $_->{id_dev} ] } grep { $i{$_->{watch}} && $_->{status} != 3 } @{$t->{metrics}}; }
	elsif ($q =~ /^SELECT c\.watch,c\.id_tm2iid,b\.id_dev FROM prov_template_metrics2iid c JOIN/) { my %i=map{$_=>1} @b; @r = map { [ $_->{watch}, $_->{id_tm2iid}, $_->{id_dev} ] } grep { $i{$_->{watch}} } @{$t->{prov_template_metrics2iid}}; }
	elsif ($q =~ /^SELECT watch,COUNT\(\*\) FROM alerts WHERE watch IN /) { my %i=map{$_=>1} @b; my %n; $n{$_->{watch}}++ foreach (grep { $i{$_->{watch}} } @{$t->{alerts}}); @r = map { [ $_, $n{$_} ] } sort keys %n; }
	elsif ($q =~ /^SELECT monitor,id_cfg_notification,name,id_alert_type FROM cfg_notifications WHERE monitor IN \(([?,]+)\)( OR id_alert_type IN \(([?,]+)\))? ORDER BY id_cfg_notification$/) {
		my ($nm,$ni)=(($1=~tr/?//),(defined $3 ? ($3=~tr/?//) : 0)); my @bb=@b; my %m=map{$_=>1} splice(@bb,0,$nm); my %i=map{$_=>1} splice(@bb,0,$ni);
		@r = map { [ $_->{monitor}, $_->{id_cfg_notification}, $_->{name}, $_->{id_alert_type} ] } sort { $a->{id_cfg_notification} <=> $b->{id_cfg_notification} } grep { $m{$_->{monitor}} || $i{$_->{id_alert_type}} } @{$t->{cfg_notifications}}; }
	elsif ($q =~ /^SELECT id_cfg_notification,COUNT\(\*\) FROM (\w+) WHERE id_cfg_notification IN \([?,]+\) GROUP BY id_cfg_notification$/) { my $tb=$1; my %i=map{$_=>1} @b; my %n;
		$n{$_->{id_cfg_notification}}++ foreach (grep { $i{$_->{id_cfg_notification}} } @{_r($t,$tb)}); @r = map { [ $_, $n{$_} ] } sort keys %n; }
	elsif ($q =~ /^SELECT id_cfg_notification,name FROM cfg_notifications WHERE monitor=\? ORDER BY id_cfg_notification$/) {
		@r = map { [ $_->{id_cfg_notification}, $_->{name} ] } sort { $a->{id_cfg_notification} <=> $b->{id_cfg_notification} } grep { $_->{monitor} eq $b[0] } @{$t->{cfg_notifications}}; }
	elsif ($q =~ /^SELECT id_cfg_notification FROM cfg_notifications WHERE monitor=\?( OR monitor IN \(([?,]+)\) OR id_alert_type IN \(([?,]+)\))? ORDER BY id_cfg_notification FOR UPDATE$/) {
		my @bb=@b; my $own=shift @bb; my $nm = defined $2 ? ($2 =~ tr/?//) : 0; my %m=map{$_=>1} splice(@bb,0,$nm); my %i=map{$_=>1} @bb;
		@r = map { [ $_->{id_cfg_notification} ] } sort { $a->{id_cfg_notification} <=> $b->{id_cfg_notification} } grep { $_->{monitor} eq $own || $m{$_->{monitor}} || $i{$_->{id_alert_type}} } @{$t->{cfg_notifications}}; }
	else { die "query not simulated: $q"; }
	return [ map { ($slice && ref($_) eq 'HASH') ? {%$_} : $_ } @r ];
}
sub selectrow_hashref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q =~ /^SELECT \* FROM (cfg_monitor|cfg_monitor_agent) WHERE (monitor|subtype)=\?$/) { my ($tb,$c)=($1,$2); my ($r) = grep { $_->{$c} eq $b[0] } @{_r($t,$tb)}; return $r ? { %$r } : undef; }
	if ($q =~ /^SELECT (monitor|subtype) AS id,description,custom FROM (cfg_monitor|cfg_monitor_agent) WHERE \1=\?( FOR UPDATE)?$/) {
		my ($c,$tb)=($1,$2); my ($r) = grep { $_->{$c} eq $b[0] } @{_r($t,$tb)}; return $r ? { id=>$r->{$c}, description=>$r->{description}, custom=>$r->{custom} } : undef;
	}
	die "query not simulated: $q";
}
sub selectrow_array {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	if ($q =~ /^SELECT COUNT\(\*\) FROM prov_template_metrics2iid WHERE id_template_metric IN \([?,]+\)$/) { my %i=map{$_=>1} @b; return scalar grep { $i{$_->{id_template_metric}} } @{$t->{prov_template_metrics2iid}}; }
	if ($q eq "SELECT COUNT(*) FROM cfg_monitor_param WHERE subtype=? AND type='xagent'") { return scalar grep { $_->{subtype} eq $b[0] && $_->{type} eq 'xagent' } @{_r($t,'cfg_monitor_param')}; }
	if ($q =~ /^SELECT COUNT\(\*\) FROM (\w+) WHERE id_cfg_notification IN \([?,]+\)$/) { my $tb=$1; my %i=map{$_=>1} @b; return scalar grep { $i{$_->{id_cfg_notification}} } @{_r($t,$tb)}; }
	if ($q =~ /^SELECT COUNT\(\*\) FROM (alerts|alerts_store) WHERE (.*)$/) { my ($tb,$w)=($1,$2); return scalar grep { _match($_,$w,[@b]) } @{_r($t,$tb)}; }
	if ($q eq 'SELECT count(DISTINCT a.id_metric) FROM cfg_views2metrics a,devices b WHERE a.id_device=b.id_dev AND a.id_cfg_view=?') {
		my %d = map { $_->{id_dev}=>1 } @{$t->{devices}}; my %m; $m{$_->{id_metric}}=1 foreach (grep { $_->{id_cfg_view} == $b[0] && $d{$_->{id_device}} } @{$t->{cfg_views2metrics}}); return scalar keys %m; }
	die "query not simulated: $q";
}
sub do {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	die "simulated failure\n" if ($t->{fail_do} && ($q =~ /$t->{fail_do}/));
	if ($q =~ /^UPDATE metrics SET status=3, refresh=1 WHERE id_metric IN \([?,]+\)$/) { my %i=map{$_=>1} @b; foreach (grep { $i{$_->{id_metric}} } @{$t->{metrics}}) { $_->{status}=3; $_->{refresh}=1; } }
	elsif ($q =~ /^UPDATE cfg_views SET nmetrics=\? WHERE id_cfg_view=\?$/) { $_->{nmetrics}=$b[0] foreach (grep { $_->{id_cfg_view} == $b[1] } @{$t->{cfg_views}}); }
	elsif ($q =~ /^DELETE FROM ([\w.]+) WHERE cid=\? AND id_dev=\? AND mname=\?$/) { my $tb=$1; $t->{$tb} = [ grep { !($_->{cid} eq $b[0] && $_->{id_dev} == $b[1] && $_->{mname} eq $b[2]) } @{_r($t,$tb)} ]; }
	elsif ($q =~ /^DELETE FROM ([\w.]+) WHERE (.*)$/) { my ($tb,$w)=($1,$2); $t->{$tb} = [ grep { ! _match($_,$w,[@b]) } @{_r($t,$tb)} ]; }
	else { die "do not simulated: $q"; }
	return 1;
}
sub begin_work { $_[0]{saved}=Storable::dclone($_[0]{t}); }
sub commit     { }
sub rollback   { %{$_[0]{t}} = %{$_[0]{saved}}; }

# What MariaDB does with db.sql, enough for what cnm-control writes
sub _count {
my ($t,$tb,$w)=@_;
	if ($w =~ /^\(id_dev,name\) IN \((.*)\)$/) {
		my @pp = ($1 =~ /\((\d+),'((?:[^']|'')*)'\)/g); my %k;
		while (@pp) { my ($d,$n)=splice(@pp,0,2); $k{"$d|$n"}=1; }
		return scalar grep { $k{"$_->{id_dev}|$_->{name}"} } @{_r($t,$tb)};
	}
	if ($w =~ /^(\w+)='([^']*)'$/) { my ($c,$v)=($1,$2); return scalar grep { ($_->{$c} // '') eq $v } @{_r($t,$tb)}; }
	if ($w =~ /^monitor IN \((.*)\) OR id_alert_type IN \(([\d,]+)\)$/) { my %m = map { s/^'|'$//gr => 1 } split(/,/,$1); my %i = map { $_=>1 } split(/,/,$2);
		return scalar grep { $m{$_->{monitor}} || $i{$_->{id_alert_type}} } @{_r($t,$tb)}; }
	if ($w =~ /^(\w+) IN \(([\d,]+)\)$/) { my ($c,$l)=($1,$2); my %i=map{$_=>1} split(/,/,$l); return scalar grep { $i{$_->{$c}} } @{_r($t,$tb)}; }
	die "check not simulated: $tb WHERE $w";
}
sub run_sql {
my ($t0,$sql)=@_;
	my $t = Storable::dclone($t0);
	my $v = qr/(?:NULL|'(?:[^']|'')*')/;
	foreach my $l (split(/\n/, $sql)) {
		next if ($l =~ /^(--|SET NAMES|START TRANSACTION|COMMIT|DELIMITER|BEGIN NOT ATOMIC|END\/\/)/ || $l eq '');
		if ($l =~ /^  IF \(SELECT COUNT\(\*\) FROM ([\w.]+) WHERE (.*)\) <> (\d+) THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '(.*)'; END IF;$/) {
			die "ERROR 1644 (45000): $4\n" if (_count($t,$1,$2) != $3); next;
		}
		if ($l =~ /^INSERT INTO ([\w.]+) \((.*?)\) VALUES \((.*)\);$/) {
			my ($tb,$c,$vs)=($1,$2,$3);
			my @c = map { s/`//gr } split(/,/,$c);
			my @v = map { $_ eq 'NULL' ? undef : (s/^'|'$//gr =~ s/''/'/gr) } ($vs =~ /($v)(?:,|$)/g);
			die "columns ".scalar(@c)." values ".scalar(@v).": $l" if (@c != @v);
			my %r; @r{@c}=@v;
			die "duplicate $tb" if ($PK{$tb} && grep { "$_->{$PK{$tb}}" eq "$r{$PK{$tb}}" } @{_r($t,$tb)});
			push @{$t->{$tb}}, \%r; next;
		}
		if ($l =~ /^UPDATE cfg_views v SET nmetrics=\(SELECT count\(DISTINCT a\.id_metric\) FROM cfg_views2metrics a,devices b WHERE a\.id_device=b\.id_dev AND a\.id_cfg_view=v\.id_cfg_view\) WHERE v\.id_cfg_view IN \(([\d,]+)\);$/) {
			my %i=map{$_=>1} split(/,/,$1); my %d = map { $_->{id_dev}=>1 } @{$t->{devices}};
			foreach my $vw (grep { $i{$_->{id_cfg_view}} } @{$t->{cfg_views}}) { my %m; $m{$_->{id_metric}}=1 foreach (grep { $_->{id_cfg_view} == $vw->{id_cfg_view} && $d{$_->{id_device}} } @{$t->{cfg_views2metrics}}); $vw->{nmetrics} = scalar keys %m; }
			next;
		}
		die "sql not simulated: $l";
	}
	%$t0 = %$t;
}

#--- Test --------------------------------------------------------------------------
package main;
my $M = 'CNMControl::Kind::MetricDef';
my $RRD = tempdir(CLEANUP=>1).'/';
sub rrd { my ($f,$c)=@_; my $p="$RRD$f"; (my $d=$p) =~ s{/[^/]+$}{}; mkdir $d; open(my $fh,'>:raw',$p) or die; print $fh $c; close $fh; return $p; }
sub slurp { my $p=shift; open(my $fh,'<:raw',$p) or return undef; local $/; return <$fh>; }
my %CONT = ('0000000001/custom_aaaa-STD.rrd' => ("RRD1" x 5000), '0000000002/custom_aaaa-STD.rrd' => ("RRD2" x 3000),
				'0000000001/custom_bbbb-STD.rrd' => 'otra', '0000000002/w_mon_tcp-1234-H0.rrd' => ('LAT' x 1000));
sub base {
	rrd($_, $CONT{$_}) foreach (keys %CONT);
	chmod 0666, "${RRD}0000000001/custom_aaaa-STD.rrd"; chmod 0640, "${RRD}0000000002/custom_aaaa-STD.rrd";	# as the engine (Store.pm:478), and another
	return {
		devices => [ { id_dev=>1, name=>'srv-01', domain=>'local' }, { id_dev=>2, name=>'srv-02', domain=>'local' } ],
		cfg_monitor_agent => [ { subtype=>'custom_aaaa', script=>'files.pl', description=>'Ficheros en /data', custom=>1 },
									  { subtype=>'custom_bbbb', script=>'files.pl', description=>'Ficheros en /tmp', custom=>1 },
									  { subtype=>'xagt_001', script=>'svc.pl', description=>'Servicio', custom=>0 } ],
		cfg_monitor => [ { monitor=>'w_mon_tcp-1234', subtype=>'mon_tcp', description=>'TCP 8080', custom=>1, params=>'host=|port=8080|pwd=secreto', severity=>2, apptype=>'Red' } ],
		metrics => [ { id_metric=>101, id_dev=>1, name=>'custom_aaaa', type=>'xagent', subtype=>'custom_aaaa', file=>'0000000001/custom_aaaa-STD.rrd', label=>'srv-01 - Ficheros', watch=>'s_custom_aaaa-11', iid=>'ALL', status=>0, refresh=>0 },
						 { id_metric=>102, id_dev=>2, name=>'custom_aaaa', type=>'xagent', subtype=>'custom_aaaa', file=>'0000000002/custom_aaaa-STD.rrd', label=>'srv-02 - Ficheros', watch=>'0', iid=>'ALL', status=>0, refresh=>0 },
						 { id_metric=>300, id_dev=>1, name=>'custom_bbbb', type=>'xagent', subtype=>'custom_bbbb', file=>'0000000001/custom_bbbb-STD.rrd', label=>'srv-01 - tmp', watch=>'0', iid=>'ALL', status=>0, refresh=>0 },
						 { id_metric=>400, id_dev=>2, name=>'w_mon_tcp-1234', type=>'latency', subtype=>'mon_tcp', file=>'0000000002/w_mon_tcp-1234-H0.rrd', label=>'srv-02 - TCP 8080', watch=>'0', iid=>'ALL', status=>0, refresh=>0 },
						 { id_metric=>500, id_dev=>2, name=>'custom_aaaa', type=>'xagent', subtype=>'custom_aaaa', file=>'x', label=>'vieja', watch=>'0', iid=>'ALL', status=>3, refresh=>1 } ],
		cfg_views => [ { id_cfg_view=>7, nmetrics=>2 }, { id_cfg_view=>8, nmetrics=>1 } ],
		cfg_views2metrics => [ { id_v2m=>1, id_cfg_view=>7, id_metric=>101, id_device=>1 }, { id_v2m=>2, id_cfg_view=>7, id_metric=>300, id_device=>1 },
									  { id_v2m=>3, id_cfg_view=>8, id_metric=>400, id_device=>2 } ],
		alerts => [ { id_alert=>9001, id_device=>1, mname=>'custom_aaaa', watch=>'s_custom_aaaa-11', cause=>"O'Reilly" }, { id_alert=>9002, id_device=>1, mname=>'custom_bbbb', watch=>'0', cause=>'x' } ],
		alerts_store => [ { id_alert=>8001, id_device=>1, mname=>'custom_aaaa', cause=>'vieja 1' }, { id_alert=>8002, id_device=>2, mname=>'custom_aaaa', cause=>'vieja 2' },
								{ id_alert=>8003, id_device=>1, mname=>'custom_bbbb', cause=>'otra' } ],
		alerts_read => [ { id_ar=>1, id_metric=>101 }, { id_ar=>2, id_metric=>300 } ],
		metric2agent => [ { id_metric=>101, monitor=>'custom_aaaa' }, { id_metric=>102, monitor=>'custom_aaaa' }, { id_metric=>300, monitor=>'custom_bbbb' } ],
		metric2latency => [ { id_metric=>400, monitor=>'w_mon_tcp-1234' } ],
		cfg_notifications => [ { id_cfg_notification=>50, monitor=>'s_custom_aaaa-11', name=>'Ficheros - NOC', id_alert_type=>11 },
									  { id_cfg_notification=>60, monitor=>'w_mon_tcp-1234', name=>'TCP 8080 - NOC', id_alert_type=>0 },
									  { id_cfg_notification=>70, monitor=>'s_custom_bbbb-22', name=>'Tmp - NOC', id_alert_type=>22 } ],
		cfg_notification2transport => [ { id_n2t=>1, id_cfg_notification=>50, id_register_transport=>1 }, { id_n2t=>2, id_cfg_notification=>60, id_register_transport=>1 },
												  { id_n2t=>3, id_cfg_notification=>70, id_register_transport=>1 } ],
		cfg_notification2app => [],
		notifications => [ { id_notification=>7001, id_cfg_notification=>50, msg=>'enviado' } ],
		alert_type => [ { id_alert_type=>11, monitor=>'s_custom_aaaa-11', cause=>'Muchos', mname=>'custom_aaaa', expr=>'v1>100', severity=>1 },
							 { id_alert_type=>22, monitor=>'s_custom_bbbb-22', cause=>'Pocos', mname=>'custom_bbbb', expr=>'v1<1', severity=>2 } ],
		tips => [ { id_tip=>1, id_ref=>'custom_aaaa', tip_type=>'agent', name=>'Descripcion', descr=>"Cuenta 'ficheros'", tip_class=>1 },
					 { id_tip=>2, id_ref=>'s_custom_aaaa-11', tip_type=>'id_alert_type', name=>'CNM-Info', descr=>'monitor', tip_class=>1 },
					 { id_tip=>3, id_ref=>'w_mon_tcp-1234', tip_type=>'latency', name=>'CNM-Info', descr=>'tcp', tip_class=>1 },
					 { id_tip=>4, id_ref=>'custom_bbbb', tip_type=>'agent', name=>'Descripcion', descr=>'otra', tip_class=>1 } ],
		cfg_monitor_param => [ { id_cfg_monitor_param=>1, subtype=>'custom_aaaa', type=>'xagent', hparam=>'h1', script=>'files.pl', enable=>1, value=>'/data' },
									  { id_cfg_monitor_param=>2, subtype=>'custom_bbbb', type=>'xagent', hparam=>'h1', script=>'files.pl', enable=>1, value=>'/tmp' } ],
		cfg_notification2device => [ { id_n2d=>1, id_cfg_notification=>50, id_device=>1, iid=>'ALL', hiid=>'', mname=>'custom_aaaa' },
											  { id_n2d=>2, id_cfg_notification=>50, id_device=>1, iid=>'ALL', hiid=>'', mname=>'custom_bbbb' } ],
		prov_template_metrics => [ { id_template_metric=>61, id_dev=>1, subtype=>'custom_aaaa', type=>'xagent' }, { id_template_metric=>62, id_dev=>2, subtype=>'custom_aaaa', type=>'xagent' },
											{ id_template_metric=>63, id_dev=>3, subtype=>'custom_aaaa', type=>'xagent' }, { id_template_metric=>64, id_dev=>1, subtype=>'custom_bbbb', type=>'xagent' } ],
		prov_template_metrics2iid => [ { id_tm2iid=>701, id_template_metric=>61, id_dev=>1, iid=>'ALL', hiid=>'', mname=>'custom_aaaa', watch=>'s_custom_aaaa-11', status=>0 },
												 { id_tm2iid=>702, id_template_metric=>62, id_dev=>2, iid=>'ALL', hiid=>'', mname=>'custom_aaaa', watch=>'0', status=>0 },
												 { id_tm2iid=>703, id_template_metric=>63, id_dev=>3, iid=>'ALL', hiid=>'', mname=>'custom_aaaa', watch=>'0', status=>1 },
												 { id_tm2iid=>704, id_template_metric=>64, id_dev=>1, iid=>'ALL', hiid=>'', mname=>'custom_bbbb', watch=>'0', status=>0 } ],
		'cnm.work_xagent' => [ { id_w=>1, cid=>'default', id_dev=>1, mname=>'custom_aaaa' }, { id_w=>2, cid=>'default', id_dev=>2, mname=>'custom_aaaa' }, { id_w=>3, cid=>'default', id_dev=>1, mname=>'custom_bbbb' } ],
		'cnm.work_latency' => [ { id_w=>1, cid=>'default', id_dev=>2, mname=>'w_mon_tcp-1234' } ],
	};
}
my @WS;
{ package FakeProv; sub istore { return bless {}, 'FakeStore'; }
  package FakeStore; sub set_graph_subtables {} sub consolidate_work_tables {} sub error { return ''; } sub errorstr { return ''; }
  sub store_crawler_work { my ($s,$dbh,$id)=@_; push @WS, $id; return 1; } }
sub ctx { my ($t,%x)=@_; @WS=(); return { dbh=>FakeMU->new($t), cid=>'default', cache=>{ subtypes=>{} }, pending=>{}, rrd_dir=>$RRD,
	provision=>sub { return bless {}, 'FakeProv'; }, %x }; }
sub un { return { kind=>'metric-def', type=>'xagent', subtype=>'custom_aaaa', description=>'Ficheros en /data', state=>'unused', @_ }; }
sub xplan { my ($t,$res,%x)=@_; my ($bk,$err) = validate_state({ version=>1, resources=>$res }); die "invalid: @$err" if (@$err); my $c=ctx($t,%x); return (make_plan($c,$bk),$c); }
sub errs { my $p=shift; return join("\n", @{$p->{errors}}, @{$p->{derived}||[]}); }

#--- validate ----------------------------------------------------------------------
{
	my ($n,$e) = $M->validate(un(description=>'  Ficheros en /data '));
	is(($e // '').'|'.join(',', map { "$_=$n->{$_}" } sort keys %$n), '|description=Ficheros en /data,kind=metric-def,mode=unused,subtype=custom_aaaa,type=xagent,unused=1', 'unused: tipo, identificador y descripcion');
	(undef,$e) = $M->validate(un(subtype=>undef)); like($e, qr/hacen falta su identificador \("subtype"/, 'sin identificador: error');
	(undef,$e) = $M->validate({ kind=>'metric-def', type=>'xagent', subtype=>'custom_aaaa', state=>'unused' }); like($e, qr/hacen falta su identificador .* y su "description"/, 'sin descripcion: error');
	(undef,$e) = $M->validate(un(from=>'xagt_004200')); like($e, qr/solo van "type", "subtype" y "description" \(sobran: from\)/, 'con otras claves: error');
	($n,$e) = $M->validate(un(state=>'absent')); is(($e // '')."|$n->{mode}", '|absent', 'absent: como unused, con su modo');
	(undef,$e) = $M->validate(un(state=>'borrar')); like($e, qr/state: "unused"/, 'state no valido');
	(undef,$e) = $M->validate(un(subtype=>"x'; drop")); like($e, qr/subtype no valido/, 'identificador raro: error');
	(undef,$e) = $M->validate({ kind=>'metric-def', type=>'xagent', from=>'xagt_004200', description=>'X', subtype=>'custom_aaaa' }); like($e, qr/"subtype" solo va con "state": "unused"/, 'subtype sin unused: error');
	(undef,$e) = $M->validate(un(type=>'snmp')); like($e, qr/type: "latency" o "xagent"/, 'tipo que no es suyo: error');
}

#--- plan --------------------------------------------------------------------------
my $TXT = "xagent 'Ficheros en /data' (custom_aaaa): se retira (unused): se borran 2 metricas de 2 equipos con sus RRD (2 ficheros, 0.0 MB; se copian comprimidos), "
		  ."1 alerta abierta y 2 alertas del historico, sus filas en 1 aviso (50; 1 fila) y en 1 vista; y 3 filas de plantilla de 3 equipos (3 instancias); "
		  ."se conservan la definicion, sus monitores y sus avisos";
{
	my $t = base();
	my ($p) = xplan($t, [ un() ]);
	is(errs($p), '', 'unused: sin errores');
	is(join("\n", map { $_->{text} } @{$p->{actions}}), $TXT, 'el plan dice todo lo que borra y lo que se queda');
	is_deeply($p->{actions}[0]{ids}, [101,102], '... sus metricas (no la que ya esta en status=3)');
	is_deeply($p->{actions}[0]{devices}, [1,2,3], '... y sus equipos: los de sus metricas y los de sus filas de plantilla');
	is_deeply(CNMControl::Core::delete_counts($p), { 'metric-def'=>1, metric=>2 }, 'cuenta 1 metric-def y sus 2 metricas (E8)');
	like(CNMControl::Core::plan_text($p), qr/BORRA: metric en 2, metric-def en 1/, '... y BORRA lo dice');
	is_deeply(CNMControl::Core::check_deletes($p,{ max_delete=>{ 'metric-def'=>2, metric=>50 } },undef), [], 'dentro de los topes');
	like(join(' ',@{CNMControl::Core::check_deletes($p,{ max_delete=>{ 'metric-def'=>2, metric=>1 } },undef)}), qr/borra 2 metric y el tope \(max_delete\.metric/, 'sus metricas, por encima del tope de metric: error');
	is_deeply(CNMControl::Core::check_deletes($p,{ max_delete=>{ 'metric-def'=>2, metric=>1 } },2), [], '... --max-delete 2 lo permite');
	($p) = xplan($t, [ un(description=>'FICHEROS EN /DATA') ]);
	is(errs($p).'|'.scalar(@{$p->{actions}}), '|1', 'la descripcion, sin mayusculas');
	($p) = xplan($t, [ un(description=>'Ficheros en /tmp') ]);
	like(errs($p), qr/custom_aaaa se llama 'Ficheros en \/data', no 'Ficheros en \/tmp': no se retira/, 'identificador y descripcion que no coinciden: error (E1)');
	($p) = xplan($t, [ un(subtype=>'custom_zzzz') ]);
	like(errs($p), qr/no hay ninguna metrica propia xagent 'custom_zzzz' \(cnm-control list metric-defs\)/, 'una que no existe: error (no sin cambios)');
	($p) = xplan($t, [ un(subtype=>'xagt_001', description=>'Servicio') ]);
	like(errs($p), qr/xagt_001 es del producto \(custom=0\): solo se retiran o se borran las propias/, 'una del producto: error');
	($p) = xplan($t, [ un(type=>'latency', subtype=>'custom_aaaa') ]);
	like(errs($p), qr/no hay ninguna metrica propia latency 'custom_aaaa'/, 'el tipo cuenta: error');
	my $t1 = base(); $t1->{metrics} = [ grep { $_->{subtype} ne 'custom_aaaa' } @{$t1->{metrics}} ]; $t1->{prov_template_metrics} = [ grep { $_->{subtype} ne 'custom_aaaa' } @{$t1->{prov_template_metrics}} ];
	($p) = xplan($t1, [ un() ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'ya retirada: sin cambios');
	# latency
	($p) = xplan(base(), [ { kind=>'metric-def', type=>'latency', subtype=>'w_mon_tcp-1234', description=>'TCP 8080', state=>'unused' } ]);
	like(join('',map { $_->{text} } @{$p->{actions}}), qr/^latency 'TCP 8080' \(w_mon_tcp-1234\): se retira \(unused\): se borran 1 metrica de 1 equipo con sus RRD \(1 fichero, .*sus filas en 0 avisos y en 1 vista; y 0 filas de plantilla de 0 equipos \(0 instancias\)/, 'latencia: sus metricas por su nombre');
}

#--- The same state uses what it retires: two steps ----------------------------------
{
	my $ctx = { mdef_deleted=>{ custom_aaaa=>{ type=>'xagent', nd=>'ficheros en /data', show=>"'Ficheros en /data' (custom_aaaa)", mode=>'unused', what=>'se retira (unused)' } } };
	my ($acc,$err) = $M->diff({ kind=>'metric-def', type=>'xagent', from=>'xagt_004200', description=>'Ficheros en /data', params=>{} }, {}, $ctx);
	like(join(' ',@$err), qr/la metrica propia 'Ficheros en \/data' \(custom_aaaa\) se retira \(unused\) en este mismo estado: eso y cambiarla son dos pasos/, 'retirarla y cambiarla: error');
	my $t = base(); my $c = ctx($t, mdef_deleted=>$ctx->{mdef_deleted}, cache=>{ subtypes=>{ custom_aaaa=>{ type=>'xagent', cfg=>1, descr=>'Ficheros en /data' } } });
	my $r = { kind=>'metric', device=>'srv-01.local', subtype=>'custom_aaaa' };
	eval { CNMControl::Kind::Metric->read($c, [ $r ]) };
	like($r->{_suberr} // '', qr/se retira \(unused\) en este mismo estado: ponerla en un equipo son dos pasos/, 'una metrica de la que se retira: error');
	$r = { kind=>'metric', device=>'srv-01.local', subtype=>'Ficheros en /data' };
	eval { CNMControl::Kind::Metric->read($c, [ $r ]) };
	like($r->{_suberr} // '', qr/se retira \(unused\)/, '... tambien nombrada por su descripcion');
	my $AR = 'CNMControl::Kind::AlertResponse';
	my $ac = { %$ctx, cache=>{ ar_sources=>{ at=>{ 's_custom_aaaa-11'=>{ monitor=>'s_custom_aaaa-11', mname=>'custom_aaaa', cause=>'Muchos' } }, cm=>{} } } };
	no warnings 'redefine'; local *CNMControl::Kind::AlertResponse::_sources = sub { return $ac->{cache}{ar_sources}; };
	($acc,$err) = $AR->diff({ kind=>'alert-response', name=>'Nuevo', monitor=>'s_custom_aaaa-11', devices=>[ 'srv-01.local' ], _mon=>{ id=>'s_custom_aaaa-11', kind=>'monitor', show=>"'Muchos'", sevs=>[1] } }, { pair=>[] }, $ac);
	like(join(' ',@$err), qr/se retira \(unused\) en este mismo estado: ponerla en los equipos de un aviso son dos pasos/, 'un aviso con equipos sobre un monitor de esa metrica: error');
}

#--- The copy (B8), the retirement and the restore ------------------------------------
my $dir = tempdir(CLEANUP=>1);
my $LIM = { max_delete=>{ 'metric-def'=>2, metric=>50 }, backup=>{ max_mb=>2048, min_free_pct=>20 } };
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, [ un() ]);
	my $um = umask(000);
	my ($sum,$be) = CNMControl::Core::backup_deletes($c,$p,"$dir/backup",$LIM, sub { return (50e9, 84e9); });
	umask($um);
	is($be // '', '', 'copia: sin errores');
	ok($sum->{bytes} >= length($CONT{'0000000001/custom_aaaa-STD.rrd'}) + length($CONT{'0000000002/custom_aaaa-STD.rrd'}), 'copia: cuenta el tamano de los RRD para los topes de espacio');
	my ($s2,$be2) = CNMControl::Core::backup_deletes($c,$p,"$dir/backup2",{ %$LIM, backup=>{ max_mb=>0, min_free_pct=>20 } }, sub { return (50e9, 84e9); });
	like($be2 // '', qr/la copia ocupa .* y el tope es 0 MB/, 'por encima de backup.max_mb: no se borra nada');
	my $sql = slurp("$dir/backup/db.sql");
	if ($ENV{CTL_KEEP_SQL}) { open(my $kf,'>:raw',$ENV{CTL_KEEP_SQL}); print $kf $sql; close($kf); }
	like($sql, qr/^INSERT INTO metrics .*'101'/m, 'db.sql: sus metricas, con su id');
	unlike($sql, qr/'300'|'custom_bbbb'|'500'/, 'db.sql: nada de la otra definicion ni de la metrica ya retirada');
	like($sql, qr/^INSERT INTO alerts_store .*'vieja 1'/m, 'db.sql: su historico (E4)');
	like($sql, qr/^INSERT INTO cfg_notification2device .*'custom_aaaa'/m, 'db.sql: sus filas en los avisos (E5)');
	like($sql, qr/^INSERT INTO prov_template_metrics2iid .*'703'/m, 'db.sql: las filas de plantilla, tambien la desactivada (E6)');
	like($sql, qr/^INSERT INTO metric2agent .*'102'/m, 'db.sql: metric2agent');
	like($sql, qr/^UPDATE cfg_views v SET nmetrics=.* WHERE v\.id_cfg_view IN \(7\);$/m, 'db.sql: el contador de sus vistas, otra vez');
	unlike($sql, qr/INSERT INTO alerts \(/, 'db.sql: sin sus alertas abiertas');
	like(slurp("$dir/backup/alertas.sql"), qr/INSERT INTO alerts .*O''Reilly/, 'alertas.sql: sus alertas abiertas, solo como registro');
	like($sql, qr/FROM cfg_monitor_agent WHERE subtype='custom_aaaa'\) <> 1 .*la definicion custom_aaaa ya no existe/, 'db.sql comprueba: la definicion sigue');
	like($sql, qr/FROM prov_template_metrics WHERE subtype='custom_aaaa'\) <> 0 /, '... no vuelve a estar en ninguna plantilla');
	like($sql, qr/FROM metrics WHERE id_metric IN \(101,102\)\) <> 0 .*sigue en metrics/, '... sus metricas ya no estan (cnm-watch)');
	like($sql, qr/FROM metrics WHERE \(id_dev,name\) IN \(\(1,'custom_aaaa'\),\(2,'custom_aaaa'\)\)\) <> 0 /, '... ni se han vuelto a crear');
	like($sql, qr/FROM cfg_notifications WHERE id_cfg_notification IN \(50\)\) <> 1 /, '... sus avisos siguen');
	like($sql, qr/FROM cfg_views WHERE id_cfg_view IN \(7\)\) <> 1 /, '... sus vistas siguen');
	my $st = JSON->new->decode(slurp("$dir/backup/state.json"));
	is(JSON->new->canonical->encode($st->{resources}), '[{"device":"srv-01.local","kind":"metric","subtype":"custom_aaaa","watch":"s_custom_aaaa-11"},{"device":"srv-02.local","kind":"metric","subtype":"custom_aaaa"}]',
		'state.json: una metrica por equipo, con su monitor');
	my $man = JSON->new->decode(slurp("$dir/backup/manifest.json"));
	is(join(',', map { "$_->{id_metric}:$_->{rrd_copy}" } @{$man->{deleted}[0]{metrics}}), '101:rrd/0000000001/custom_aaaa-STD.rrd.gz,102:rrd/0000000002/custom_aaaa-STD.rrd.gz', 'manifest: cada metrica con su RRD');
	my $lee = slurp("$dir/backup/LEEME.txt");
	like($lee, qr/workset -c default -i 1,2,3/, 'LEEME: el workset de sus equipos');

	# Retire
	$c->{backup_dir} = "$dir/backup";
	my $e = apply_plan($c,$p);
	is_deeply($e, [], 'unused: aplica');
	is(join(',', map { "$_->{id_metric}=$_->{status}" } sort { $a->{id_metric} <=> $b->{id_metric} } @{$t->{metrics}}), '101=3,102=3,300=0,400=0,500=3', '... sus metricas con status=3; las otras, igual (E3)');
	is(join(',', map { (-e "$RRD$_" ? 1 : 0) } sort keys %CONT), '0,1,0,1', '... sus RRD ya no estan en su sitio; los otros, si');
	is(scalar(() = glob("$RRD*/*.removed-*")), 0, '... ni queda el apartado (.removed-...)');
	my $out = ''; IO::Uncompress::Gunzip::gunzip("$dir/backup/rrd/0000000001/custom_aaaa-STD.rrd.gz" => \$out);
	is($out, $CONT{'0000000001/custom_aaaa-STD.rrd'}, '... la copia comprimida es el RRD (E2)');
	is(sprintf('%04o', (stat("$dir/backup/rrd/0000000001/custom_aaaa-STD.rrd.gz"))[2] & 07777).'|'.sprintf('%04o', (stat("$dir/backup/rrd/0000000001"))[2] & 07777), '0600|0700', '... solo para root');
	is(join(',', map { scalar(@{$t->{$_}}) } qw(cfg_views2metrics alerts alerts_store alerts_read metric2agent cfg_notification2device cnm.work_xagent)), '2,1,1,1,1,1,1',
		'... fuera de vistas, alertas, historico, alerts_read, metric2agent, avisos y tablas de trabajo; lo de la otra, igual');
	is(join(',', map { "$_->{id_cfg_view}=$_->{nmetrics}" } @{$t->{cfg_views}}), '7=1,8=1', '... el contador de su vista, recontado (E7)');
	is(join(',', map { $_->{id_template_metric} } @{$t->{prov_template_metrics}}).'|'.join(',', map { $_->{id_tm2iid} } @{$t->{prov_template_metrics2iid}}), '64|704', '... sin sus filas de plantilla (E6)');
	is(scalar(@{$t->{cfg_monitor_agent}}).'|'.scalar(@{$t->{cfg_notifications}}), '3|3', '... la definicion y los avisos se quedan');
	is(join(',', @WS), '1,2,3', '... y workset de sus equipos');
	my $p2 = make_plan(ctx($t), validate_state({ version=>1, resources=>[ un() ] }));
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', '... y el plan repetido, sin cambios');

	# Restore: first db.sql (once cnm-watch has deleted the rows), then the RRD
	my $t2 = Storable::dclone($t);
	eval { FakeMU::run_sql($t2, $sql); };
	like($@, qr/alguna metrica sigue en metrics \(cnm-watch la quita en un minuto\)/, 'restaurar antes de que cnm-watch borre las filas: para');
	$t->{metrics} = [ grep { $_->{status} != 3 } @{$t->{metrics}} ];		# cnm-watch
	$t->{alerts}=$orig->{alerts}=[];		# the open alerts are not put back (B)
	$orig->{metrics} = [ grep { $_->{status} != 3 } @{$orig->{metrics}} ];
	FakeMU::run_sql($t, $sql);
	$_->{'cnm.work_xagent'} = [] foreach ($t,$orig);		# the work tables: workset
	my $norm = sub { my $x = Storable::dclone(shift); foreach my $tb (keys %$x) { next if (ref($x->{$tb}) ne 'ARRAY'); my $k=$PK{$tb};
		my $j = JSON->new->canonical; $x->{$tb} = [ sort { $j->encode($a) cmp $j->encode($b) } map { my $r=$_; +{ map { ($_ => (defined $r->{$_} ? "$r->{$_}" : undef)) } keys %$r } } @{$x->{$tb}} ]; } return $x; };
	is_deeply($norm->($t), $norm->($orig), 'restaurar: db.sql deja las tablas como estaban, con los mismos ids (menos alertas abiertas y tablas de trabajo)');
	my $o1 = `cd / && sh $dir/backup/restaurar-rrd.sh 2>&1; echo rc=\$?`;
	like($o1, qr/OK ${RRD}0000000001\/custom_aaaa-STD\.rrd.*rc=0/s, 'restaurar-rrd.sh devuelve los RRD (desde cualquier directorio)');
	is(join(',', map { sprintf('%04o', (stat("$RRD$_"))[2] & 07777) } ('0000000001/custom_aaaa-STD.rrd','0000000002/custom_aaaa-STD.rrd')), '0666,0640', '... con sus permisos de antes, no los de la umask');
	is(slurp("${RRD}0000000002/custom_aaaa-STD.rrd"), $CONT{'0000000002/custom_aaaa-STD.rrd'}, '... iguales que antes');
	my $o2 = `sh $dir/backup/restaurar-rrd.sh 2>&1; echo rc=\$?`;
	like($o2, qr/EXISTE ${RRD}0000000001\/custom_aaaa-STD\.rrd.*rc=1/s, '... y otra vez, no pisa ninguno (rc=1)');
	eval { FakeMU::run_sql($t, $sql); };
	like($@, qr/ERROR 1644 .*vuelve a estar en alguna plantilla/, 'restaurar dos veces: para');
}

#--- Failures: everything back -----------------------------------------------------------
{
	my $t = base();
	my ($p,$c) = xplan($t, [ un() ]);
	my $b0 = Storable::dclone($t);
	$t->{fail_do} = '^DELETE FROM prov_template_metrics WHERE';
	my $bd = tempdir(CLEANUP=>1); $c->{backup_dir} = $bd;
	my $e = apply_plan($c,$p);
	like(join(' ',@$e), qr/metricas propias \(deshecho\): simulated failure/, 'un fallo en la base: se deshace');
	delete $t->{fail_do};
	is_deeply($t, $b0, '... las tablas como estaban');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT), '1,1,1,1', '... y los RRD en su sitio, iguales');
	is(scalar(() = glob("$RRD*/*.removed-*")).'|'.scalar(@WS), '0|0', '... sin apartados y sin workset');

	$t = base(); ($p,$c) = xplan($t, [ un() ]);
	$bd = tempdir(CLEANUP=>1); $c->{backup_dir} = $bd;
	mkdir "$bd/rrd"; mkdir "$bd/rrd/0000000002"; open(my $fh,'>',"$bd/rrd/0000000002/custom_aaaa-STD.rrd.gz"); close $fh;
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/RRD: no se puede crear .*custom_aaaa-STD\.rrd\.gz .*\(no se ha borrado nada\)/, 'la copia de un RRD falla: no se borra nada');
	is(join(',', map { "$_->{id_metric}=$_->{status}" } grep { $_->{subtype} eq 'custom_aaaa' } @{$t->{metrics}}), '101=0,102=0,500=3', '... las metricas siguen');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT), '1,1,1,1', '... y los RRD, en su sitio');

	# A copy that does not read back as the RRD: nothing is deleted
	$t = base(); ($p,$c) = xplan($t, [ un() ]);
	$bd = tempdir(CLEANUP=>1); $c->{backup_dir} = $bd;
	{
		no warnings 'redefine';
		local *CNMControl::MetricDelete::gzip = sub { my ($in,$out)=@_; return IO::Compress::Gzip::gzip(\"corto" => $out); };
		$e = apply_plan($c,$p);
	}
	like(join(' ',@$e), qr/RRD: la copia .*custom_aaaa-STD\.rrd\.gz no tiene el tamano del RRD .*\(no se ha borrado nada\)/, 'una copia que no es el RRD: no se borra nada');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT).'|'.scalar(grep { $_->{status} == 3 } @{$t->{metrics}}), '1,1,1,1|1', '... los RRD y las metricas, como estaban');
	{
		no warnings 'redefine';
		local *CNMControl::MetricDelete::gunzip = sub { $IO::Uncompress::Gunzip::GunzipError = 'roto'; return 0; };
		$t = base(); ($p,$c) = xplan($t, [ un() ]); $c->{backup_dir} = tempdir(CLEANUP=>1);
		$e = apply_plan($c,$p);
	}
	like(join(' ',@$e), qr/la copia .* no se puede leer/, 'una copia que no se puede leer: no se borra nada');

	$t = base(); ($p,$c) = xplan($t, [ un() ]);
	push @{$t->{metrics}}, { id_metric=>103, id_dev=>3, name=>'custom_aaaa', type=>'xagent', subtype=>'custom_aaaa', file=>'', label=>'nueva', watch=>'0', iid=>'ALL', status=>0, refresh=>0 };
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/sus metricas han cambiado despues del plan/, 'precondicion: una metrica nueva entre plan y apply');
	is(scalar(grep { $_->{status} == 3 } @{$t->{metrics}}), 1, '... y no retira nada');

	$t = base(); ($p,$c) = xplan($t, [ un() ]);
	$_->{description}='Otro nombre' foreach (grep { $_->{subtype} eq 'custom_aaaa' } @{$t->{cfg_monitor_agent}});
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/ahora se llama 'Otro nombre' \(cambiada despues del plan\)/, 'precondicion: renombrada en la consola entre plan y apply');

	# --no-backup: the RRD go, without copy
	$t = base(); ($p,$c) = xplan($t, [ un() ]);
	$e = apply_plan($c,$p);
	is_deeply($e, [], 'sin copia (--no-backup): aplica');
	is(join(',', map { (-e "$RRD$_" ? 1 : 0) } sort keys %CONT).'|'.scalar(() = glob("$RRD*/*.removed-*")), '0,1,0,1|0', '... sus RRD, borrados');
	rrd($_, $CONT{$_}) foreach (keys %CONT);
}

#--- "absent" (F1 to F4 of 11-dic-2026) ------------------------------------------------
sub ab { return un(state=>'absent', @_); }
my $LAT = { kind=>'metric-def', type=>'latency', subtype=>'w_mon_tcp-1234', description=>'TCP 8080', state=>'absent' };
{
	my $t = base();
	my ($p) = xplan($t, [ ab() ]);
	is(errs($p), '', 'absent: sin errores');
	my $tx = join('', map { $_->{text} } @{$p->{actions}});
	like($tx, qr/^xagent 'Ficheros en \/data' \(custom_aaaa\): se borra \(absent\): se borran 2 metricas de 2 equipos /, 'absent: el plan empieza como unused');
	like($tx, qr/; y la definicion \(con 1 parametro\), su documentacion, 1 monitor \(s_custom_aaaa-11 'Muchos'\) y 1 aviso \(50 'Ficheros - NOC'\) con 2 filas de dispositivo, 1 transporte, 0 aplicaciones, 1 aviso enviado \(historico\)$/,
		'... y dice la definicion, sus monitores y sus avisos, con lo que arrastran');
	unlike($tx, qr/se conservan/, '... y no dice que se conserve nada');
	is_deeply(CNMControl::Core::delete_counts($p), { 'metric-def'=>1, metric=>2, monitor=>1, 'alert-response'=>1 }, 'cuenta sus metricas, monitores y avisos para sus topes (F1)');
	like(join(' ',@{CNMControl::Core::check_deletes($p,{ max_delete=>{ 'metric-def'=>2, metric=>50, monitor=>0, 'alert-response'=>10 } },undef)}), qr/borra 1 monitor y el tope \(max_delete\.monitor/, '... por encima del tope de monitor: error');
	($p) = xplan($t, [ $LAT ]);
	like(join('', map { $_->{text} } @{$p->{actions}}), qr/; y la definicion, su documentacion, 0 monitores y 1 aviso \(60 'TCP 8080 - NOC'\) con 0 filas de dispositivo, 1 transporte/, 'absent de latencia: sus avisos directos (monitor = su identificador)');
	($p) = xplan($t, [ ab(subtype=>'custom_zzzz') ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'absent de una que no existe: sin cambios (ya borrada)');
	($p) = xplan($t, [ ab(subtype=>'xagt_001', description=>'Servicio') ]);
	like(errs($p), qr/xagt_001 es del producto/, 'absent de una del producto: error');
	($p) = xplan($t, [ ab(description=>'Otra') ]);
	like(errs($p), qr/custom_aaaa se llama 'Ficheros en \/data', no 'Otra': no se borra/, 'absent: identificador y descripcion que no coinciden');
	($p) = xplan($t, [ ab(), un() ]);
	like(errs($p), qr/custom_aaaa: dos veces en este estado/, 'unused y absent de la misma: error');
	my $t2 = base(); push @{$t2->{cfg_notifications}}, { id_cfg_notification=>80, monitor=>'s_custom_aaaa-11', name=>'Viejo', id_alert_type=>0 };
	($p) = xplan($t2, [ ab() ]);
	like(errs($p), qr/el monitor s_custom_aaaa-11: el aviso 80 'Viejo' tiene monitor 's_custom_aaaa-11' e id_alert_type 0, que no coinciden: no se borra nada/, 'un aviso de sus monitores incoherente: error (A de 0062)');
}

#--- absent: two steps --------------------------------------------------------------------
{
	my $t = base();
	my $c = ctx($t);
	my ($bk) = validate_state({ version=>1, resources=>[ ab(), { kind=>'monitor', monitor=>'s_custom_aaaa-11', cause=>'Muchos', state=>'absent' } ] });
	my $p = make_plan($c,$bk);
	is(errs($p).'|'.join(',', map { "$_->{kind}" } @{$p->{actions}}), '|metric-def', 'absent y el borrado de uno de sus monitores: solo el absent');
	like(join(' ',@{$p->{warnings}}), qr/el monitor s_custom_aaaa-11 'Muchos' lo borra ya la metrica propia 'Ficheros en \/data' \(custom_aaaa\)/, '... con un aviso');
	my $ctx = { mdef_deleted=>{ custom_aaaa=>{ type=>'xagent', nd=>'ficheros en /data', show=>"'Ficheros en /data' (custom_aaaa)", mode=>'absent', what=>'se borra (absent)' },
										 'w_mon_tcp-1234'=>{ type=>'latency', nd=>'tcp 8080', show=>"'TCP 8080' (w_mon_tcp-1234)", mode=>'absent', what=>'se borra (absent)' } } };
	my $cur = { cat=>{ type=>'xagent', cfg=>1 }, info=>{}, rows=>{}, by=>{}, taken=>{}, use=>{}, declared=>{} };
	my ($acc,$err) = CNMControl::Kind::Monitor->diff({ kind=>'monitor', subtype=>'custom_aaaa', cause=>'Nuevo', expr=>{ 1=>'v1>5' } }, $cur, $ctx);
	like(join(' ',@$err), qr/se borra \(absent\) en este mismo estado, con sus monitores: un monitor suyo son dos pasos/, 'un monitor nuevo de esa metrica: error');
	($acc,$err) = eval { CNMControl::Kind::AlertResponse->diff({ kind=>'alert-response', name=>'Nuevo', monitor=>'w_mon_tcp-1234', _mon=>{ id=>'w_mon_tcp-1234', kind=>'latency', show=>"'TCP 8080'", sevs=>[2] } }, { pair=>[] }, $ctx) };
	like(join(' ',@{$err || [ "muere: $@" ]}), qr/se borra \(absent\) en este mismo estado, con sus avisos: un aviso suyo son dos pasos/, 'un aviso nuevo de la de latencia, sin equipos: error');
	my $w;
	($acc,$err,$w) = CNMControl::Kind::AlertResponse->diff({ kind=>'alert-response', id=>60, name=>'TCP 8080 - NOC', absent=>1 }, { row=>{ id_cfg_notification=>60, monitor=>'w_mon_tcp-1234', name=>'TCP 8080 - NOC' } }, $ctx);
	is(scalar(@$acc).'|'.join(' ',@$err), '0|', 'absent y el borrado de uno de sus avisos: el aviso, nada');
	like(join(' ',@$w), qr/el aviso 60 'TCP 8080 - NOC' lo borra ya la metrica propia 'TCP 8080'/, '... con un aviso');
	my $r = { kind=>'metric', device=>'srv-01.local', subtype=>'custom_aaaa' };
	my $c2 = ctx(base(), mdef_deleted=>$ctx->{mdef_deleted}, cache=>{ subtypes=>{ custom_aaaa=>{ type=>'xagent', cfg=>1, descr=>'Ficheros en /data' } } });
	eval { CNMControl::Kind::Metric->read($c2, [ $r ]) };
	like($r->{_suberr} // '', qr/se borra \(absent\) en este mismo estado: ponerla en un equipo son dos pasos/, 'una metrica de ella: error');
}

#--- absent: copy, delete, restore -------------------------------------------------------------
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, [ ab(), $LAT ]);
	my $bd = tempdir(CLEANUP=>1);
	my ($sum,$be) = CNMControl::Core::backup_deletes($c,$p,"$bd/backup",$LIM, sub { return (50e9, 84e9); });
	is($be // '', '', 'absent, copia: sin errores');
	my $sql = slurp("$bd/backup/db.sql");
	if ($ENV{CTL_KEEP_SQL2}) { open(my $kf,'>:raw',$ENV{CTL_KEEP_SQL2}); print $kf $sql; close($kf); }
	like($sql, qr/^INSERT INTO cfg_monitor_agent .*'custom_aaaa'/m, 'db.sql: la definicion xagent');
	like($sql, qr/^INSERT INTO cfg_monitor_param .*'\/data'/m, '... sus parametros');
	like($sql, qr/^INSERT INTO cfg_monitor \(.*'w_mon_tcp-1234'/m, '... la de latencia');
	like($sql, qr/^INSERT INTO tips .*'Cuenta ''ficheros'''/m, '... su documentacion');
	like($sql, qr/^INSERT INTO alert_type .*'s_custom_aaaa-11'/m, '... sus monitores');
	like($sql, qr/^INSERT INTO cfg_notifications .*'Ficheros - NOC'.*\n(.*\n)*INSERT INTO cfg_notification2transport .*'50'/m, '... sus avisos y despues sus tablas');
	unlike($sql, qr/'s_custom_bbbb-22'|'Tmp - NOC'|'Ficheros en \/tmp'/, '... nada de la otra');
	is(scalar(() = $sql =~ /^INSERT INTO cfg_notification2device .*'custom_aaaa'/mg), 1, '... y cada fila de un aviso, una sola vez (va con su aviso)');
	like($sql, qr/FROM cfg_monitor_agent WHERE subtype='custom_aaaa'\) <> 0 .*la definicion custom_aaaa ya existe otra vez/, 'db.sql comprueba: la definicion no existe (F4)');
	like($sql, qr/FROM alert_type WHERE monitor IN \('s_custom_aaaa-11'\) OR id_alert_type IN \(11\)\) <> 0 /, '... ni sus monitores');
	like($sql, qr/FROM cfg_notifications WHERE id_cfg_notification IN \(50,60\)\) <> 0 |FROM cfg_notifications WHERE id_cfg_notification IN \(50\)\) <> 0 /, '... ni sus avisos');
	unlike($sql, qr/IN \(50\)\) <> 1 /, '... (y no pide que su aviso siga, porque lo devuelve)');
	my $st = JSON->new->decode(slurp("$bd/backup/state.json"));
	is(JSON->new->canonical->encode($st->{resources}),
		'[{"apptype":"Red","description":"TCP 8080","from":"mon_tcp","kind":"metric-def","params":{"port":"8080"},"severity":2,"type":"latency"},{"device":"srv-02.local","kind":"metric","subtype":"TCP 8080"}]',
		'state.json: la de latencia con su base y sus parametros (sin el secreto ni los vacios) y su metrica por su descripcion; la xagent, no (F3)');
	my ($ns,$ne) = validate_state({ version=>1, resources=>$st->{resources} });
	is(join(' ',@$ne), '', '... y es un estado valido');
	my $lee = slurp("$bd/backup/LEEME.txt");
	like($lee, qr/custom_aaaa es una copia de xagent y su fila no dice de que subtipo salio: state.json no la crea; se restaura con db.sql/, 'LEEME: la xagent, solo con db.sql');
	like($lee, qr/sh restaurar-rrd\.sh/, 'LEEME: restaurar-rrd.sh');

	$c->{backup_dir} = "$bd/backup";
	$c->{cache}{subtypes} = { custom_aaaa=>{ type=>'xagent' } };
	my $e = apply_plan($c,$p);
	is_deeply($e, [], 'absent: aplica');
	ok(! exists $c->{cache}{subtypes}, '... y olvida el catalogo de subtipos (ha cambiado)');
	is(join(',', map { $_->{subtype} } @{$t->{cfg_monitor_agent}}).'|'.join(',', map { $_->{monitor} } @{$t->{cfg_monitor}}), 'custom_bbbb,xagt_001|', '... sin las definiciones');
	is(join(',', map { $_->{monitor} } @{$t->{alert_type}}).'|'.join(',', map { $_->{id_cfg_notification} } @{$t->{cfg_notifications}}), 's_custom_bbbb-22|70', '... sin sus monitores ni sus avisos; los de la otra, igual');
	is(join(',', map { $_->{id_tip} } @{$t->{tips}}).'|'.join(',', map { $_->{id_cfg_monitor_param} } @{$t->{cfg_monitor_param}}), '4|2', '... sin su documentacion ni sus parametros');
	is(join(',', map { scalar(@{$t->{$_}}) } qw(cfg_notification2transport notifications cfg_notification2device)), '1,0,0', '... sin las tablas de sus avisos');
	is(join(',', map { "$_->{id_metric}=$_->{status}" } sort { $a->{id_metric} <=> $b->{id_metric} } @{$t->{metrics}}), '101=3,102=3,300=0,400=3,500=3', '... sus metricas, como unused');
	is(join(',', map { (-e "$RRD$_" ? 1 : 0) } sort keys %CONT), '0,1,0,0', '... y sus RRD');
	is(join(',', @WS), '1,2,3,2', '... y workset de sus equipos (los de cada una)');
	my $p2 = make_plan(ctx($t), validate_state({ version=>1, resources=>[ ab(), $LAT ] }));
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', '... y el plan repetido, sin cambios');

	# Restore: db.sql (after cnm-watch) and restaurar-rrd.sh
	$t->{metrics} = [ grep { $_->{status} != 3 } @{$t->{metrics}} ];
	$_->{alerts}=[] foreach ($t,$orig); $orig->{metrics} = [ grep { $_->{status} != 3 } @{$orig->{metrics}} ];
	FakeMU::run_sql($t, $sql);
	foreach my $x ($t,$orig) { $x->{'cnm.work_xagent'} = []; $x->{'cnm.work_latency'} = []; }
	my $norm = sub { my $x = Storable::dclone(shift); foreach my $tb (keys %$x) { next if (ref($x->{$tb}) ne 'ARRAY');
		my $j = JSON->new->canonical; $x->{$tb} = [ sort { $j->encode($a) cmp $j->encode($b) } map { my $r=$_; +{ map { ($_ => (defined $r->{$_} ? "$r->{$_}" : undef)) } keys %$r } } @{$x->{$tb}} ]; } return $x; };
	is_deeply($norm->($t), $norm->($orig), 'restaurar: db.sql lo devuelve todo, con los mismos ids (menos alertas abiertas y tablas de trabajo)');
	my $o1 = `sh $bd/backup/restaurar-rrd.sh 2>&1; echo rc=\$?`;
	like($o1, qr/rc=0$/, 'restaurar-rrd.sh: rc=0');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT), '1,1,1,1', '... los RRD, iguales');
	eval { FakeMU::run_sql($t, $sql); };
	like($@, qr/ERROR 1644 .*la definicion custom_aaaa ya existe otra vez/, 'restaurar dos veces: para');
	rrd($_, $CONT{$_}) foreach (keys %CONT);
}

#--- absent: preconditions --------------------------------------------------------------
{
	my $t = base(); my ($p,$c) = xplan($t, [ ab() ]);
	push @{$t->{alert_type}}, { id_alert_type=>33, monitor=>'s_custom_aaaa-33', cause=>'Nuevo', mname=>'custom_aaaa', expr=>'v1>1', severity=>1 };
	my $b0 = Storable::dclone($t);
	my $e = apply_plan($c,$p);
	like(join(' ',@$e), qr/sus monitores han cambiado despues del plan/, 'precondicion: un monitor nuevo entre plan y apply');
	is_deeply($t, $b0, '... y no borra nada');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT), '1,1,1,1', '... ni toca los RRD');
	$t = base(); ($p,$c) = xplan($t, [ ab() ]);
	push @{$t->{cfg_notifications}}, { id_cfg_notification=>81, monitor=>'s_otro', name=>'Ajeno', id_alert_type=>11 };
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/sus avisos han cambiado despues del plan/, 'precondicion: un aviso nuevo de sus monitores (por id_alert_type)');
	$t = base(); ($p,$c) = xplan($t, [ ab() ]);
	$_->{custom} = 0 foreach (grep { $_->{subtype} eq 'custom_aaaa' } @{$t->{cfg_monitor_agent}});
	$b0 = Storable::dclone($t);
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/custom_aaaa.*: ahora es del producto \(custom=0\): no se toca/, 'precondicion: la definicion pasa a ser del producto');
	is_deeply($t, $b0, '... y no borra nada');
}

#--- restaurar-rrd.sh: a path that cannot go in a script --------------------------------
{
	my $i = { metrics=>[ { id_metric=>1, id_dev=>1, name=>'x', type=>'xagent', file=>"0000000001/it's.rrd", rrd=>"/x/it's.rrd", bytes=>1, mode=>0666, uid=>0, gid=>0, device=>'d' } ], views=>[], avisos=>[] };
	no warnings 'redefine';
	local *CNMControl::Core::sql_rows = sub { return []; };
	my $b = CNMControl::MetricDelete::backup(bless({}, 'FakeMU'), $i, '/x/');
	like($b->{error} // '', qr/ruta de RRD que no se puede escribir en un script/, 'una ruta con comilla: error, no un script roto');
}

#--- list metric-defs ------------------------------------------------------------------
{
	my $c = ctx(base());
	my $f = sub { return join(' ; ', map { my $x=$_; join('|', map { $x->{$_} } qw(identificador tipo base descripcion metricas equipos)) } @{ $M->listing($c, { @_ }) }); };
	is($f->(), 'w_mon_tcp-1234|latency|mon_tcp|TCP 8080|1|1 ; custom_aaaa|xagent|files.pl|Ficheros en /data|2|2 ; custom_bbbb|xagent|files.pl|Ficheros en /tmp|1|1',
		'list metric-defs: las propias, con su uso (no las del producto, ni las metricas en status=3)');
	is($f->(type=>'xagent', search=>'/TMP'), 'custom_bbbb|xagent|files.pl|Ficheros en /tmp|1|1', '--type y --search (sin mayusculas)');
}

done_testing();
