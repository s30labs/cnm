#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of deleting the metrics of a device (20261209-cnmcontrol-0003; PROY-CNM-cnm-control-Diseno
# §3.17, B6 and G1 to G9 of 14-dic-2026):
#   { "kind": "metric", "device": "...", "subtype": "...", "state": "absent" }, with "instances"
#   (a selector) for the ones with instances; and "instances": {..., "exact": true}, that
#   deletes the instances it leaves out. As the console: CNMControl::MetricDelete (status=3,
#   RRD copied, alerts, history, views, avisos; SNMP: metric2snmp, cnm.work_snmp and the alert
#   mon_snmp) and the template row with status=1. The community is never in the copy: db.sql
#   takes it from the device (v1/v2); with v3 the column is the id of a profile.
#
#   cd /opt/cnm/control && perl t/CTL_metric_delete.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Storable;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(validate_state make_plan apply_plan);
use CNMControl::Kind::Metric;
use CNMControl::MetricDelete;

#--- A database of the tables the delete touches (as t/CTL_metricdef_unused.t) ---------
#--- A database of the tables the retirement touches ---------------------------------
package FakeMU;
my %PK = (metrics=>'id_metric', cfg_views2metrics=>'id_v2m', alerts=>'id_alert', alerts_store=>'id_alert', alerts_read=>'id_ar',
			 metric2agent=>'id_metric', metric2latency=>'id_metric', cfg_notification2device=>'id_n2d', prov_template_metrics=>'id_template_metric',
			 prov_template_metrics2iid=>'id_tm2iid', 'cnm.work_xagent'=>'id_w', 'cnm.work_latency'=>'id_w', cfg_views=>'id_cfg_view',
			 cfg_notifications=>'id_cfg_notification', cfg_notification2transport=>'id_n2t', notifications=>'id_notification', alert_type=>'monitor', tips=>'id_tip',
			 cfg_monitor_param=>'id_cfg_monitor_param', cfg_monitor_agent=>'subtype', cfg_monitor=>'monitor', metric2snmp=>'id_metric', 'cnm.work_snmp'=>'id_w');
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
	if ($w =~ /^mname='mon_snmp' AND id_device IN \(([\d,]+)\)$/) { my %i=map{$_=>1} split(/,/,$1); return (($row->{mname} // '') eq 'mon_snmp') && $i{$row->{id_device} // ''} ? 1 : 0; }
	if ($w eq "subtype='custom_aaaa'" || $w =~ /^subtype='([^']*)'$/) { (my $v = $w) =~ s/^subtype='|'$//g; return $row->{subtype} eq $v; }
	die "condition not simulated: $w";
}
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my $slice = $attr && $attr->{Slice}; my @r;
	my $tpl = sub { my ($x)=@_; my ($tm) = grep { $_->{id_template_metric} == $x->{id_template_metric} } @{_r($t,'prov_template_metrics')}; return $tm; };
	# Metric::read (0003)
	if ($q =~ /^SELECT id_dev,version FROM devices WHERE id_dev IN/) { my %i=map{$_=>1} @b; @r = map { [ $_->{id_dev}, $_->{version} ] } grep { $i{$_->{id_dev}} } @{$t->{devices}}; }
	elsif ($q =~ /^SELECT t\.id_dev,t\.subtype,i\.iid,i\.label,i\.status,i\.watch,i\.mname,i\.id_tm2iid FROM prov_template_metrics t JOIN prov_template_metrics2iid i ON i\.id_template_metric=t\.id_template_metric WHERE t\.id_dev IN \(([?,]+)\) AND t\.subtype IN/) {
		my $n=($1=~tr/?//); my @bb=@b; my %d=map{$_=>1} splice(@bb,0,$n); my %su=map{$_=>1} @bb;
		foreach my $x (@{_r($t,'prov_template_metrics2iid')}) { my $tm=$tpl->($x) or next; next if (! ($d{$tm->{id_dev}} && $su{$tm->{subtype}}));
			push @r, { id_dev=>$tm->{id_dev}, subtype=>$tm->{subtype}, map { ($_ => $x->{$_}) } qw(iid label status watch mname id_tm2iid) }; } }
	elsif ($q =~ /^SELECT id_dev,subtype,iid,label,name,status,watch FROM metrics WHERE id_dev IN \(([?,]+)\) AND subtype IN \([?,]+\) AND type='snmp' AND status<>3 AND iid NOT IN \('ALL','TABLE'\)$/) {
		my $n=($1=~tr/?//); my @bb=@b; my %d=map{$_=>1} splice(@bb,0,$n); my %su=map{$_=>1} @bb;
		@r = map { my $m=$_; +{ map { ($_ => $m->{$_}) } qw(id_dev subtype iid label name status watch) } } grep { $d{$_->{id_dev}} && $su{$_->{subtype}} && $_->{type} eq 'snmp' && $_->{status} != 3 && $_->{iid} !~ /^(ALL|TABLE)$/ } @{$t->{metrics}}; }
	elsif ($q =~ /^SELECT id_metric,id_dev,name,status,c_label,watch FROM metrics WHERE id_dev IN \(([?,]+)\) AND name IN/) {
		my $n=($1=~tr/?//); my @bb=@b; my %d=map{$_=>1} splice(@bb,0,$n); my %m=map{$_=>1} @bb;
		@r = map { my $m=$_; +{ map { ($_ => $m->{$_}) } qw(id_metric id_dev name status c_label watch) } } grep { $d{$_->{id_dev}} && $m{$_->{name}} } @{$t->{metrics}}; }
	elsif ($q =~ /^SELECT id_cfg_view,id_metric FROM cfg_views2metrics WHERE id_metric IN/) { my %i=map{$_=>1} @b; @r = map { [ $_->{id_cfg_view}, $_->{id_metric} ] } grep { $i{$_->{id_metric}} } @{$t->{cfg_views2metrics}}; }
	elsif ($q =~ /^SELECT monitor,mname FROM alert_type WHERE monitor IN/) { my %i=map{$_=>1} @b; @r = map { [ $_->{monitor}, $_->{mname} ] } grep { $i{$_->{monitor}} } @{_r($t,'alert_type')}; }
	elsif ($q =~ /^SELECT monitor,mname,cause FROM alert_type WHERE mname IN/) { my %i=map{$_=>1} @b; @r = map { [ $_->{monitor}, $_->{mname}, $_->{cause} ] } grep { $i{$_->{mname}} } @{_r($t,'alert_type')}; }
	elsif ($q =~ /FROM prov_default_metrics2device WHERE id_dev IN/ || $q =~ /FROM cfg_app2device WHERE id_dev IN/) { @r = (); }
	elsif ($q eq 'SELECT i.id_tm2iid,i.status FROM prov_template_metrics t JOIN prov_template_metrics2iid i ON i.id_template_metric=t.id_template_metric WHERE t.id_dev=? AND i.mname=? ORDER BY i.id_tm2iid') {
		@r = map { +{ id_tm2iid=>$_->{id_tm2iid}, status=>$_->{status} } } sort { $a->{id_tm2iid} <=> $b->{id_tm2iid} } grep { my $tm=$tpl->($_); $tm && $tm->{id_dev} == $b[0] && $_->{mname} eq $b[1] } @{_r($t,'prov_template_metrics2iid')}; }
	elsif ($q =~ /^SELECT id_metric FROM metrics WHERE id_metric IN \(([?,]+)\) AND id_dev=\? AND status<>3 ORDER BY id_metric FOR UPDATE$/) {
		my $n=($1=~tr/?//); my @bb=@b; my %i=map{$_=>1} splice(@bb,0,$n); @r = map { [ $_->{id_metric} ] } sort { $a->{id_metric} <=> $b->{id_metric} } grep { $i{$_->{id_metric}} && $_->{id_dev} == $bb[0] && $_->{status} != 3 } @{$t->{metrics}}; }
	elsif ($q =~ /^SELECT id_tm2iid FROM prov_template_metrics2iid WHERE id_tm2iid IN \([?,]+\) AND status=0 ORDER BY id_tm2iid FOR UPDATE$/) {
		my %i=map{$_=>1} @b; @r = map { [ $_->{id_tm2iid} ] } sort { $a->{id_tm2iid} <=> $b->{id_tm2iid} } grep { $i{$_->{id_tm2iid}} && "$_->{status}" eq '0' } @{_r($t,'prov_template_metrics2iid')}; }
	elsif ($q =~ /^SELECT s\.\*, d\.community AS cnmctl_dcom, d\.version AS cnmctl_dver FROM metric2snmp s JOIN metrics m ON m\.id_metric=s\.id_metric LEFT JOIN devices d ON d\.id_dev=m\.id_dev WHERE s\.id_metric IN \([?,]+\) ORDER BY s\.id_metric$/) {
		my %i=map{$_=>1} @b;
		foreach my $x (sort { $a->{id_metric} <=> $b->{id_metric} } grep { $i{$_->{id_metric}} } @{_r($t,'metric2snmp')}) {
			my ($m) = grep { $_->{id_metric} == $x->{id_metric} } @{$t->{metrics}} or next; my ($d) = grep { $_->{id_dev} == $m->{id_dev} } @{$t->{devices}};
			push @r, { %$x, cnmctl_dcom=>($d ? $d->{community} : undef), cnmctl_dver=>($d ? $d->{version} : undef) }; } }
	elsif ($q =~ /^SELECT id_metric FROM metrics WHERE type='(latency|xagent)' AND (name|subtype)=\? AND status<>3 ORDER BY id_metric( FOR UPDATE)?$/) {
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
sub selectcol_arrayref {
my ($s,$q,$attr,$v)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	return [ map { $_->{id_dev} } grep { ($_->{ip} // '') eq $v } @{$t->{devices}} ] if ($q =~ /WHERE ip=\?/);
	return [ map { $_->{id_dev} } grep { lc("$_->{name}.$_->{domain}") eq $v } @{$t->{devices}} ];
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
	if ($q eq 'SELECT id_template_metric FROM prov_template_metrics WHERE id_dev=? AND subtype=? AND id_dest=?') { my ($x) = grep { $_->{id_dev} == $b[0] && $_->{subtype} eq $b[1] } @{_r($t,'prov_template_metrics')}; return $x ? ($x->{id_template_metric}) : (); }
	if ($q eq 'SELECT COUNT(*) FROM prov_template_metrics2iid WHERE id_template_metric=? AND hiid=?') { return scalar grep { $_->{id_template_metric} == $b[0] && $_->{hiid} eq $b[1] } @{_r($t,'prov_template_metrics2iid')}; }
	if ($q =~ /^SELECT COUNT\(\*\) FROM alerts WHERE mname='mon_snmp' AND id_device IN \([?,]+\)$/) { my %i=map{$_=>1} @b; return scalar grep { $_->{mname} eq 'mon_snmp' && $i{$_->{id_device}} } @{_r($t,'alerts')}; }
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
	elsif ($q eq 'UPDATE prov_template_metrics2iid SET status=0 WHERE id_template_metric=? AND hiid=?') { $_->{status}=0 foreach (grep { $_->{id_template_metric} == $b[0] && $_->{hiid} eq $b[1] } @{_r($t,'prov_template_metrics2iid')}); }
	elsif ($q =~ /^UPDATE prov_template_metrics2iid SET status=1 WHERE id_tm2iid IN \([?,]+\)$/) { my %i=map{$_=>1} @b; $_->{status}=1 foreach (grep { $i{$_->{id_tm2iid}} } @{_r($t,'prov_template_metrics2iid')}); }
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
	if ($w =~ /^id_tm2iid IN \(([\d,]+)\) AND status=1$/) { my %i=map{$_=>1} split(/,/,$1); return scalar grep { $i{$_->{id_tm2iid}} && "$_->{status}" eq '1' } @{_r($t,$tb)}; }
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
		if ($l =~ /^INSERT INTO metric2snmp \((.*?)\) SELECT (.*) FROM devices d WHERE d\.id_dev=(\d+);$/) {
			my ($c,$vs,$id)=($1,$2,$3); my @c = map { s/`//gr } split(/,/,$c);
			my @v = map { $_ eq 'NULL' ? undef : ($_ eq 'd.community') ? ((grep { $_->{id_dev} == $id } @{$t->{devices}})[0] // {})->{community} : (s/^'|'$//gr =~ s/''/'/gr) } ($vs =~ /($v|d\.community)(?:,|$)/g);
			die "columns ".scalar(@c)." values ".scalar(@v).": $l" if (@c != @v);
			next if (! grep { $_->{id_dev} == $id } @{$t->{devices}});
			my %r; @r{@c}=@v; die "duplicate metric2snmp" if (grep { $_->{id_metric} == $r{id_metric} } @{_r($t,'metric2snmp')}); push @{$t->{metric2snmp}}, \%r; next;
		}
		if ($l =~ /^UPDATE prov_template_metrics2iid SET status=0 WHERE id_tm2iid IN \(([\d,]+)\);$/) { my %i=map{$_=>1} split(/,/,$1); $_->{status}=0 foreach (grep { $i{$_->{id_tm2iid}} } @{_r($t,'prov_template_metrics2iid')}); next; }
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
my $RRD = tempdir(CLEANUP=>1).'/';
sub rrd { my ($f,$c)=@_; my $p="$RRD$f"; (my $d=$p) =~ s{/[^/]+$}{}; mkdir $d; open(my $fh,'>:raw',$p) or die; print $fh $c; close $fh; return $p; }
sub slurp { my $p=shift; open(my $fh,'<:raw',$p) or return undef; local $/; return <$fh>; }
my $SECRET = 'comunidad-secreta';
my %CONT = ('0000000001/traffic_mibii_if-1-STD.rrd' => ('IF1' x 3000), '0000000001/traffic_mibii_if-2-STD.rrd' => ('IF2' x 2000),
				'0000000001/traffic_mibii_if-4-STD.rrd' => ('IF4' x 1000), '0000000002/mib2_uptime-STD.rrd' => ('UP' x 500),
				'0000000001/w_mon_tcp-1-H0.rrd' => ('LAT' x 700));
my $CAT = { traffic_mibii_if=>{ type=>'snmp', cfg=>2, instances=>1, lapse=>300, descr=>'TRAFICO EN INTERFAZ' },
				mib2_uptime=>{ type=>'snmp', cfg=>1, lapse=>300, descr=>'UPTIME' },
				'w_mon_tcp-1'=>{ type=>'latency', cfg=>1, lapse=>300, descr=>'TCP 80' } };
sub lab { return "TRAFICO EN INTERFAZ $_[0] (srv-01.local)"; }
use Digest::MD5 qw(md5_hex);
sub hi { return substr(md5_hex($_[0]),0,20); }
sub base {
	rrd($_, $CONT{$_}) foreach (keys %CONT);
	chmod 0666, "$RRD$_" foreach (keys %CONT);
	my %m = (type=>'snmp', subtype=>'traffic_mibii_if', id_dev=>1, watch=>'0', refresh=>0);
	return {
		devices => [ { id_dev=>1, name=>'srv-01', domain=>'local', version=>'2', community=>$SECRET },
						 { id_dev=>2, name=>'srv-02', domain=>'local', version=>'3', community=>'7' } ],
		metrics => [ { %m, id_metric=>201, name=>'traffic_mibii_if-1', iid=>'1', label=>lab('eth0'), file=>'0000000001/traffic_mibii_if-1-STD.rrd', status=>0, watch=>'s_if-1' },
						 { %m, id_metric=>202, name=>'traffic_mibii_if-2', iid=>'2', label=>lab('eth1'), file=>'0000000001/traffic_mibii_if-2-STD.rrd', status=>0 },
						 { %m, id_metric=>204, name=>'traffic_mibii_if-4', iid=>'4', label=>lab('eth3'), file=>'0000000001/traffic_mibii_if-4-STD.rrd', status=>0 },
						 { %m, id_metric=>205, name=>'traffic_mibii_if-5', iid=>'5', label=>lab('eth4'), file=>'x', status=>3, refresh=>1 },
						 { id_metric=>301, id_dev=>2, name=>'mib2_uptime', type=>'snmp', subtype=>'mib2_uptime', iid=>'ALL', label=>'UPTIME (srv-02.local)', file=>'0000000002/mib2_uptime-STD.rrd', status=>0, watch=>'0', refresh=>0 },
						 { id_metric=>401, id_dev=>1, name=>'w_mon_tcp-1', type=>'latency', subtype=>'mon_tcp', iid=>'ALL', label=>'TCP 80 (srv-01.local)', file=>'0000000001/w_mon_tcp-1-H0.rrd', status=>0, watch=>'0', refresh=>0 } ],
		metric2snmp => [ { id_metric=>201, community=>$SECRET, version=>'2', oid=>'.1.3.6.1.2.1.2.2.1.10.1|.1.3.6.1.2.1.2.2.1.16.1', params=>'' },
							  { id_metric=>202, community=>$SECRET, version=>'2', oid=>'.1.3.6.1.2.1.2.2.1.10.2', params=>'' },
							  { id_metric=>204, community=>$SECRET, version=>'2', oid=>'.1.3.6.1.2.1.2.2.1.10.4', params=>'' },
							  { id_metric=>301, community=>'7', version=>'3', oid=>'.1.3.6.1.2.1.1.3.0', params=>'' } ],
		metric2latency => [ { id_metric=>401, monitor=>'w_mon_tcp-1' } ], metric2agent => [],
		prov_template_metrics => [ { id_template_metric=>61, id_dev=>1, subtype=>'traffic_mibii_if', type=>'snmp' }, { id_template_metric=>62, id_dev=>2, subtype=>'mib2_uptime', type=>'snmp' },
											{ id_template_metric=>63, id_dev=>1, subtype=>'w_mon_tcp-1', type=>'latency' } ],
		prov_template_metrics2iid => [ { id_tm2iid=>801, id_template_metric=>61, id_dev=>1, iid=>'1', hiid=>hi('1'), label=>lab('eth0'), mname=>'traffic_mibii_if-1', watch=>'s_if-1', status=>0 },
												 { id_tm2iid=>802, id_template_metric=>61, id_dev=>1, iid=>'2', hiid=>hi('2'), label=>lab('eth1'), mname=>'traffic_mibii_if-2', watch=>'0', status=>0 },
												 { id_tm2iid=>803, id_template_metric=>61, id_dev=>1, iid=>'3', hiid=>hi('3'), label=>lab('eth2'), mname=>'traffic_mibii_if-3', watch=>'0', status=>1 },
												 { id_tm2iid=>805, id_template_metric=>61, id_dev=>1, iid=>'5', hiid=>hi('5'), label=>lab('eth4'), mname=>'traffic_mibii_if-5', watch=>'0', status=>0 },
												 { id_tm2iid=>810, id_template_metric=>62, id_dev=>2, iid=>'ALL', hiid=>'', label=>'UPTIME', mname=>'mib2_uptime', watch=>'0', status=>0 },
												 { id_tm2iid=>820, id_template_metric=>63, id_dev=>1, iid=>'ALL', hiid=>'', label=>'TCP 80', mname=>'w_mon_tcp-1', watch=>'0', status=>0 } ],
		alert_type => [ { id_alert_type=>11, monitor=>'s_if-1', cause=>'IF alto', mname=>'traffic_mibii_if', expr=>'v1>1', severity=>1 } ],
		cfg_views => [ { id_cfg_view=>7, nmetrics=>2 } ],
		cfg_views2metrics => [ { id_v2m=>1, id_cfg_view=>7, id_metric=>201, id_device=>1 }, { id_v2m=>2, id_cfg_view=>7, id_metric=>401, id_device=>1 } ],
		alerts => [ { id_alert=>9100, id_device=>1, mname=>'mon_snmp', watch=>'0', cause=>'sin respuesta' }, { id_alert=>9101, id_device=>1, mname=>'traffic_mibii_if-1', watch=>'s_if-1', cause=>'alto' },
						{ id_alert=>9102, id_device=>2, mname=>'mon_snmp', watch=>'0', cause=>'sin respuesta v3' } ],
		alerts_store => [ { id_alert=>8001, id_device=>1, mname=>'traffic_mibii_if-1', cause=>'vieja' } ],
		alerts_read => [ { id_ar=>1, id_metric=>201 } ],
		cfg_notifications => [ { id_cfg_notification=>50, monitor=>'s_if-1', name=>'IF - NOC', id_alert_type=>11 } ],
		cfg_notification2device => [ { id_n2d=>1, id_cfg_notification=>50, id_device=>1, iid=>'1', hiid=>hi('1'), mname=>'traffic_mibii_if-1' } ],
		'cnm.work_snmp' => [ map { { id_w=>$_->[0], cid=>'default', id_dev=>$_->[1], mname=>$_->[2] } } ([1,1,'traffic_mibii_if-1'],[2,1,'traffic_mibii_if-2'],[3,1,'traffic_mibii_if-4'],[4,2,'mib2_uptime']) ],
		'cnm.work_latency' => [ { id_w=>1, cid=>'default', id_dev=>1, mname=>'w_mon_tcp-1' } ],
		'cnm.work_xagent' => [],
	};
}
my @WS;
{ package FakeProv; sub istore { return bless {}, 'FakeStore'; }
  package FakeStore; sub set_graph_subtables {} sub consolidate_work_tables {} sub error { return ''; } sub errorstr { return ''; }
  sub store_crawler_work { my ($s,$dbh,$id)=@_; push @WS, $id; return 1; } }
sub ctx { my ($t,%x)=@_; @WS=(); return { dbh=>FakeMU->new($t), cid=>'default', cache=>{ subtypes=>Storable::dclone($CAT) }, pending=>{}, rrd_dir=>$RRD,
	provision=>sub { return bless {}, 'FakeProv'; }, %x }; }
sub xplan { my ($t,$res,%x)=@_; my ($bk,$err) = validate_state({ version=>1, resources=>$res }); die "invalid: @$err" if (@$err); my $c=ctx($t,%x); return (make_plan($c,$bk),$c); }
sub errs { my $p=shift; return join("\n", @{$p->{errors}}, @{$p->{derived}||[]}); }
sub acts { my $p=shift; return join(' | ', map { "$_->{op}: $_->{text}" } @{$p->{actions}}); }
sub ab { return { kind=>'metric', device=>'srv-01.local', subtype=>'traffic_mibii_if', state=>'absent', @_ }; }
sub ex { my %s=@_; return { kind=>'metric', device=>'srv-01.local', subtype=>'traffic_mibii_if', instances=>{ exact=>JSON::true, %s } }; }
my $LIM = { max_delete=>{ metric=>50 }, backup=>{ max_mb=>2048, min_free_pct=>20 } };

#--- validate ----------------------------------------------------------------------
{
	my $v = sub { my ($n,$e) = CNMControl::Kind::Metric->validate($_[0]); return $e // ''; };
	is($v->(ab(instances=>{ key=>['eth0'] })), '', 'absent con selector: valido');
	like($v->(ab(c_label=>'x')), qr/con "state": "absent" no vale "c_label"/, 'absent con c_label: error');
	like($v->(ab(watch=>'s_if-1')), qr/no vale "watch"/, 'absent con watch: error');
	like($v->(ab(state=>'borrar')), qr/state: "absent" o "present"/, 'state desconocido: error');
	like($v->(ab(instances=>{ key=>['eth0'], exact=>JSON::true })), qr/exact no vale con "state": "absent"/, 'absent y exact: error');
	like($v->(ex(key=>['eth0'], exact=>JSON::false)), qr/instances\.exact: true, o no ponerlo/, 'exact false: error');
	like($v->(ex(key=>['eth0'], exact=>'si')), qr/instances\.exact: true/, 'exact "si": error');
	is($v->(ex(key=>['eth0'])), '', 'exact true: valido');
	my ($n) = CNMControl::Kind::Metric->validate(ex(key=>['eth0']));
	is($n->{instances}{exact}, 1, '... y el selector lo lleva');
	isnt(CNMControl::Kind::Metric->key({ %$n }), CNMControl::Kind::Metric->key({ %$n, absent=>1 }), 'absent y presente del mismo selector: claves distintas');
	my ($bk,$e) = validate_state({ version=>1, resources=>[ { %{ex(key=>['eth0'])}, _from_profile=>1 } ] });
	like(join(' ',@$e), qr/"instances" con "exact" borra las demas: solo desde un fichero con -f/, 'exact desde un perfil: error (G6)');
	($bk,$e) = validate_state({ version=>1, resources=>[ { %{ab(instances=>{ all=>JSON::true })}, _from_profile=>1 } ] });
	like(join(' ',@$e), qr/borrar \("state": "absent"\) solo desde un fichero con -f/, 'absent desde un perfil: error');
}

#--- plan: absent ------------------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, [ ab(instances=>{ key=>['eth0','eth3'] }) ]);
	is(errs($p), '', 'absent de dos instancias: sin errores');
	is(scalar(@{$p->{actions}}), 1, '... una accion');
	my $x = $p->{actions}[0];
	is(join('|', $x->{op}, join(',',@{$x->{ids}}), join(',',@{$x->{tpl}}), $x->{count}), 'delete|201,204|801|2', '... borra 201 y 204 (la de sin plantilla, G5), desactiva la fila 801, y cuenta 2');
	like($x->{text}, qr/^srv-01\.local traffic_mibii_if \(instancias: clave 'eth0', 'eth3'\): se borran 2 instancias \('eth0', 'eth3' \(sin fila en la plantilla\)\): se borran 2 metricas de 1 equipo con sus RRD \(2 ficheros, /, '... el plan nombra las instancias y la que no tiene fila en la plantilla');
	like($x->{text}, qr/1 alerta abierta y 1 alerta del historico, sus filas en 1 aviso \(50; 1 fila\) y en 1 vista; y la alerta mon_snmp de su equipo \(hay 1 abierta\); y se desactiva 1 fila de la plantilla del equipo$/, '... con lo que arrastra, la alerta mon_snmp y la plantilla');
	is_deeply(CNMControl::Core::delete_counts($p), { metric=>2 }, 'cuenta 2 metricas para el tope (G7)');
	like(join(' ',@{CNMControl::Core::check_deletes($p,{ max_delete=>{ metric=>1 } },undef)}), qr/borra 2 metric y el tope/, '... por encima del tope: error');

	($p) = xplan($t, [ ab(instances=>{ key=>['eth9'] }) ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'absent de una clave que no esta: sin cambios');
	like(join(' ',@{$p->{warnings}}), qr/la clave 'eth9' no corresponde a ninguna instancia/, '... con un aviso');
	($p) = xplan($t, [ ab(instances=>{ key=>['eth4'] }) ]);
	is(join('|', map { join(',',@{$_->{ids}}).':'.join(',',@{$_->{tpl}}) } @{$p->{actions}}), ':805', 'una metrica ya con status=3: no se cuenta; su fila activa de plantilla se desactiva');
	($p) = xplan($t, [ ab(instances=>{ key=>['eth2'] }) ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p), '0|', 'una instancia inactiva y sin metrica: nada que borrar');
	($p) = xplan($t, [ ab() ]);
	like(errs($p), qr/traffic_mibii_if tiene instancias: hace falta "instances": \{"all": true\} para borrarlas todas/, 'absent sin selector en un subtipo con instancias: error (G1)');
	($p) = xplan($t, [ ab(instances=>{ all=>JSON::true }) ]);
	is(join(',', @{$p->{actions}[0]{ids}}).'|'.join(',', @{$p->{actions}[0]{tpl}}), '201,202,204|801,802,805', 'absent de todas: todas sus metricas y sus filas activas');
	($p) = xplan($t, [ ab(device=>'srv-09.local', instances=>{ all=>JSON::true }) ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'absent en un equipo que no existe: sin cambios');
	($p) = xplan($t, [ { kind=>'metric', device=>'srv-02.local', subtype=>'mib2_uptime', state=>'absent' } ]);
	is(join(',', @{$p->{actions}[0]{ids}}).'|'.join(',', @{$p->{actions}[0]{tpl}}), '301|810', 'absent de una metrica sin instancias: la metrica y su fila');
	($p) = xplan($t, [ { kind=>'metric', device=>'srv-02.local', subtype=>'mib2_uptime', state=>'absent', instances=>{ all=>JSON::true } } ]);
	like(errs($p), qr/"instances" solo vale para metricas SNMP con instancias/, '... con selector: error');
	($p) = xplan($t, [ { kind=>'metric', device=>'srv-01.local', subtype=>'mib2_uptime', state=>'absent' } ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'absent de una metrica que el equipo no tiene: sin cambios');
	my @asked; ($p) = xplan($t, [ ab(device=>'srv-02.local', instances=>{ all=>JSON::true }) ], discover=>sub { push @asked, $_[1]; return (undef,'no'); });
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.scalar(@asked), '0||0', 'absent sin plantilla ni metricas: sin cambios, y no se pregunta al equipo');
	($p) = xplan($t, [ ab(instances=>{ key=>['eth0'] }) ], pending=>{ 'srv-01.local'=>1 });
	like(errs($p), qr/se crea en este estado: borrar una metrica suya son dos pasos/, 'absent en un equipo que se crea en el estado: error');
}

#--- plan: two steps (claims) -------------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, [ ab(instances=>{ key=>['eth0'] }), { kind=>'metric', device=>'srv-01.local', subtype=>'traffic_mibii_if', instances=>{ key=>['eth0'] }, watch=>'s_if-1' } ]);
	like(errs($p), qr/la instancia iid 1 \('eth0'\) la borra otro recurso de este estado .*: son dos pasos/, 'borrar una instancia y cambiarla en el mismo estado: error');
	($p) = xplan($t, [ { kind=>'metric', device=>'srv-01.local', subtype=>'traffic_mibii_if', instances=>{ key=>['eth0'] } }, ab(instances=>{ key=>['eth0'] }) ]);
	like(errs($p), qr/la instancia iid 1 \('eth0'\) la pide otro recurso de este estado .* y este la borra: son dos pasos/, '... y al reves');
	($p) = xplan($t, [ ab(instances=>{ key=>['eth0'] }), ab(instances=>{ iid=>['1'] }) ]);
	like(errs($p), qr/ya la borra otro recurso de este estado/, 'dos recursos que borran la misma instancia: error');
	($p) = xplan($t, [ { kind=>'metric', device=>'srv-01.local', subtype=>'w_mon_tcp-1', state=>'absent' }, { kind=>'metric', device=>'srv-01.local', subtype=>'w_mon_tcp-1', c_label=>'x' } ]);
	like(errs($p), qr/la metrica la borra otro recurso de este estado .*: borrarla y cambiarla son dos pasos/, 'borrar una metrica sin instancias y cambiarla: error');
	($p) = xplan($t, [ { kind=>'metric', device=>'srv-01.local', subtype=>'w_mon_tcp-1', c_label=>'x' }, { kind=>'metric', device=>'srv-01.local', subtype=>'w_mon_tcp-1', state=>'absent' } ]);
	like(errs($p), qr/la metrica la pide otro recurso de este estado .* y este la borra: son dos pasos/, '... y al reves');
}

#--- plan: exact ------------------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, [ ex(key=>['eth0']) ]);
	is(errs($p), '', 'exact: sin errores');
	my ($x) = grep { $_->{op} eq 'delete' } @{$p->{actions}};
	is(join(',',@{$x->{ids}}).'|'.join(',',@{$x->{tpl}}), '202,204|802,805', 'exact deja eth0: borra eth1 y eth3 (sin plantilla), desactiva eth1 y la fila activa de eth4; eth2 ya inactiva, nada');
	like($x->{text}, qr/^srv-01\.local traffic_mibii_if \("exact": deja clave 'eth0'\): se borran 3 instancias \('eth1', 'eth3' \(sin fila en la plantilla\), 'eth4'\)/, '... el plan lo dice');
	($p) = xplan($t, [ ex(key=>['nada'], missing=>'warn') ]);
	like(errs($p), qr/"exact" no elige ninguna instancia: las borraria todas/, 'exact que no elige ninguna: error (G4)');
	($p) = xplan($t, [ ex(all=>JSON::true) ]);
	is(scalar(grep { $_->{op} eq 'delete' } @{$p->{actions}}).'|'.errs($p), '0|', 'exact de todas: nada que borrar');
	($p) = xplan($t, [ ex(key=>['eth0']), { kind=>'metric', device=>'srv-01.local', subtype=>'traffic_mibii_if', instances=>{ key=>['eth1'] }, watch=>'s_if-1' } ]);
	like(errs($p), qr/la instancia iid 2 \('eth1'\) la borra otro recurso de este estado/, 'exact y otro recurso que pide una de las que borra: error');
	($p) = xplan($t, [ { kind=>'metric', device=>'srv-01.local', subtype=>'traffic_mibii_if', instances=>{ key=>['eth1'] }, watch=>'s_if-1' }, ex(key=>['eth0']) ]);
	like(errs($p), qr/la instancia iid 2 \('eth1'\) la pide otro recurso de este estado .* y este la borra/, '... y al reves');
	# exact keeps an inactive one that it picks: it is activated, and the others deleted (G8: deleting first, in apply)
	($p) = xplan($t, [ ex(key=>['eth0','eth2']) ]);
	is(join(',', map { $_->{op} } @{$p->{actions}}), 'instance,delete', 'exact con una inactiva elegida: la activa y borra las demas');
}

#--- copy, delete, restore ----------------------------------------------------------------
my $ALL = [ ab(instances=>{ key=>['eth0','eth3'] }), { kind=>'metric', device=>'srv-02.local', subtype=>'mib2_uptime', state=>'absent' },
				{ kind=>'metric', device=>'srv-01.local', subtype=>'w_mon_tcp-1', state=>'absent' } ];
{
	my $t = base(); my $orig = Storable::dclone($t);
	my ($p,$c) = xplan($t, $ALL);
	is(errs($p), '', 'tres borrados: sin errores');
	my $bd = tempdir(CLEANUP=>1);
	my ($sum,$be) = CNMControl::Core::backup_deletes($c,$p,"$bd/backup",$LIM, sub { return (50e9, 84e9); });
	is($be // '', '', 'copia: sin errores');
	my $sql = slurp("$bd/backup/db.sql");
	if ($ENV{CTL_KEEP_SQL3}) { open(my $kf,'>:raw',$ENV{CTL_KEEP_SQL3}); print $kf $sql; close($kf); }
	my $all = join('', map { slurp($_) // '' } glob("$bd/backup/*"));
	unlike($all, qr/\Q$SECRET\E/, 'la community no esta en ningun fichero de la copia (G3)');
	like($sql, qr/^INSERT INTO metric2snmp \(`community`,`id_metric`,`oid`,`params`,`version`\) SELECT d\.community,'201',.* FROM devices d WHERE d\.id_dev=1;$/m, 'db.sql: metric2snmp de v2 toma la community del equipo');
	like($sql, qr/^INSERT INTO metric2snmp \(`community`,`id_metric`,`oid`,`params`,`version`\) VALUES \('7','301',/m, '... la de v3 copia el id del perfil');
	like($sql, qr/FROM devices WHERE id_dev IN \(1\)\) <> 1 .*alguno de sus equipos ya no existe/, '... y comprueba que el equipo sigue');
	like($sql, qr/^UPDATE prov_template_metrics2iid SET status=0 WHERE id_tm2iid IN \(801\);$/m, '... vuelve a activar sus filas de plantilla');
	like($sql, qr/FROM prov_template_metrics2iid WHERE id_tm2iid IN \(801\) AND status=1\) <> 1 /, '... si siguen y estan inactivas');
	like(slurp("$bd/backup/alertas.sql"), qr/'mon_snmp'.*\n(.*\n)*.*'mon_snmp'/, 'alertas.sql: las alertas mon_snmp de los dos equipos');
	my $st = JSON->new->decode(slurp("$bd/backup/state.json"));
	is(JSON->new->canonical->encode($st->{resources}),
		'[{"device":"srv-01.local","instances":{"key":["eth0","eth3"]},"kind":"metric","subtype":"traffic_mibii_if"},{"device":"srv-02.local","kind":"metric","subtype":"mib2_uptime"},{"device":"srv-01.local","kind":"metric","subtype":"w_mon_tcp-1"}]',
		'state.json: cada metrica, las instancias por su clave (G9)');
	like(slurp("$bd/backup/LEEME.txt"), qr/toma la community de su equipo \(no esta en la copia\)/, 'LEEME: la community');

	$c->{backup_dir} = "$bd/backup";
	my $e = apply_plan($c,$p);
	is_deeply($e, [], 'aplica');
	is(join(',', map { "$_->{id_metric}=$_->{status}" } sort { $a->{id_metric} <=> $b->{id_metric} } @{$t->{metrics}}), '201=3,202=0,204=3,205=3,301=3,401=3', '... metricas con status=3; eth1, intacta');
	is(join(',', map { $_->{id_metric} } @{$t->{metric2snmp}}), '202', '... metric2snmp, solo la de eth1');
	is(join(',', map { $_->{mname} } @{$t->{'cnm.work_snmp'}}).'|'.scalar(@{$t->{'cnm.work_latency'}}), 'traffic_mibii_if-2|0', '... sus tablas de trabajo');
	is(join(',', map { $_->{id_alert} } @{$t->{alerts}}), '', '... sus alertas y las mon_snmp de sus equipos');
	is(join(',', map { "$_->{id_tm2iid}=$_->{status}" } @{$t->{prov_template_metrics2iid}}), '801=1,802=0,803=1,805=0,810=1,820=1', '... sus filas de plantilla, inactivas');
	is(join(',', map { (-e "$RRD$_" ? 1 : 0) } sort keys %CONT), '0,1,0,0,0', '... sus RRD (eth1 sigue)');
	is(join(',', @WS), '1,2', '... un workset de sus equipos, al final');
	my $p2 = make_plan(ctx($t), validate_state({ version=>1, resources=>$ALL }));
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', 'el plan repetido: sin cambios');

	# Restore: cnm-watch first (its rows go), db.sql, restaurar-rrd.sh
	$_->{metrics} = [ grep { $_->{status} != 3 } @{$_->{metrics}} ] foreach ($t,$orig);
	$_->{alerts} = [] foreach ($t,$orig);
	FakeMU::run_sql($t, $sql);
	$_->{'cnm.work_snmp'} = $_->{'cnm.work_latency'} = [] foreach ($t,$orig);
	my $norm = sub { my $x = Storable::dclone(shift); foreach my $tb (keys %$x) { next if (ref($x->{$tb}) ne 'ARRAY');
		my $j = JSON->new->canonical; $x->{$tb} = [ sort { $j->encode($a) cmp $j->encode($b) } map { my $r=$_; +{ map { ($_ => (defined $r->{$_} ? "$r->{$_}" : undef)) } keys %$r } } @{$x->{$tb}} ]; } return $x; };
	# metric 205 (status 3 before) is gone in both
	is_deeply($norm->($t), $norm->($orig), 'restaurar: db.sql lo devuelve todo, con la community del equipo y la fila de plantilla activa');
	my $o = `sh $bd/backup/restaurar-rrd.sh 2>&1; echo rc=\$?`;
	like($o, qr/rc=0$/, 'restaurar-rrd.sh: rc=0');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT), '1,1,1,1,1', '... los RRD, iguales');
	is(join(',', map { sprintf('%o', (stat("$RRD$_"))[2] & 07777) } sort keys %CONT), '666,666,666,666,666', '... con sus permisos');
	eval { FakeMU::run_sql($t, $sql); };
	like($@, qr/ERROR 1644/, 'restaurar dos veces: para');
	rrd($_, $CONT{$_}) foreach (keys %CONT);
}

#--- the community of the device is not the one of metric2snmp: nothing ---------------------
{
	my $t = base(); $t->{metric2snmp}[0]{community} = 'otra';
	my ($p,$c) = xplan($t, [ ab(instances=>{ key=>['eth0'] }) ]);
	my ($sum,$be) = CNMControl::Core::backup_deletes($c,$p,tempdir(CLEANUP=>1)."/backup",$LIM, sub { return (50e9, 84e9); });
	like($be // '', qr/metric2snmp de traffic_mibii_if-1 \(id_metric 201\) no tiene la community o la version de su equipo: no se copia la community y no se puede restaurar: no se borra nada/, 'community distinta de la del equipo: error en la copia (G3)');
	unlike($be // '', qr/otra|\Q$SECRET\E/, '... sin escribir ninguna de las dos');
	$t = base(); $t->{metric2snmp}[3]{community} = 'publico';
	($p,$c) = xplan($t, [ { kind=>'metric', device=>'srv-02.local', subtype=>'mib2_uptime', state=>'absent' } ]);
	($sum,$be) = CNMControl::Core::backup_deletes($c,$p,tempdir(CLEANUP=>1)."/backup",$LIM, sub { return (50e9, 84e9); });
	like($be // '', qr/con SNMPv3 la community tiene que ser el id de un perfil, y no es un numero/, 'v3 con algo que no es un perfil: error');
	unlike($be // '', qr/publico/, '... sin escribirlo');
	$t = base(); $t->{devices}[0]{version} = '1';
	($p,$c) = xplan($t, [ ab(instances=>{ key=>['eth0'] }) ]);
	($sum,$be) = CNMControl::Core::backup_deletes($c,$p,tempdir(CLEANUP=>1)."/backup",$LIM, sub { return (50e9, 84e9); });
	like($be // '', qr/no tiene la community o la version de su equipo/, 'version distinta de la del equipo: error');
}

#--- preconditions ------------------------------------------------------------------------
{
	my $t = base(); my ($p,$c) = xplan($t, [ ab(instances=>{ key=>['eth0','eth3'] }) ]);
	$_->{status}=3 foreach (grep { $_->{id_metric} == 204 } @{$t->{metrics}});
	my $b0 = Storable::dclone($t);
	my $e = apply_plan($c,$p);
	like(join(' ',@$e), qr/srv-01\.local traffic_mibii_if: sus metricas han cambiado despues del plan/, 'precondicion: una metrica borrada entre plan y apply');
	is_deeply($t, $b0, '... y no borra nada');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT), '1,1,1,1,1', '... ni toca los RRD');
	$t = base(); ($p,$c) = xplan($t, [ ab(instances=>{ key=>['eth0'] }) ]);
	$_->{status}=1 foreach (grep { $_->{id_tm2iid} == 801 } @{$t->{prov_template_metrics2iid}});
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/sus filas de plantilla han cambiado despues del plan/, 'precondicion: su fila de plantilla desactivada entre plan y apply');
	$t = base(); ($p,$c) = xplan($t, [ ab(instances=>{ key=>['eth0'] }) ]);
	$t->{fail_do} = 'DELETE FROM metric2snmp'; $b0 = Storable::dclone($t);
	$e = apply_plan($c,$p);
	like(join(' ',@$e), qr/borrar \(deshecho\)/, 'un fallo a medias: se deshace');
	delete $t->{fail_do}; delete $b0->{fail_do};
	is_deeply($t, $b0, '... la base, como estaba');
	is(join(',', map { slurp("$RRD$_") eq $CONT{$_} ? 1 : 0 } sort keys %CONT), '1,1,1,1,1', '... y los RRD vuelven a su nombre');
	is(scalar(() = glob("$RRD*/*.removed-*")), 0, '... sin apartados');
	# Without copy (--no-backup): it deletes, and the RRD is removed without copy
	$t = base(); ($p,$c) = xplan($t, [ { kind=>'metric', device=>'srv-01.local', subtype=>'w_mon_tcp-1', state=>'absent' } ]);
	$e = apply_plan($c,$p);
	is(join(' ',@$e).'|'.(-e "${RRD}0000000001/w_mon_tcp-1-H0.rrd" ? 1 : 0), '|0', 'sin copia (--no-backup): borra');
	rrd($_, $CONT{$_}) foreach (keys %CONT);
}

#--- G8: in the apply, deleting before the activation and its provisioning ------------------
{
	my $t = base(); my ($p,$c) = xplan($t, [ ex(key=>['eth0','eth2']) ]);
	my @seen;
	no warnings 'redefine';
	local *FakeProv::prov_do_set_device_metric; *FakeProv::prov_do_set_device_metric = sub { my ($s,$in)=@_; push @seen, join(',', map { "$_->{id_metric}=$_->{status}" } grep { $_->{id_metric} =~ /^20[24]$/ } @{$t->{metrics}}); };
	eval { apply_plan($c,$p); };		# what comes after the provisioning is not simulated here (t/CTL_flow.t)
	is($seen[0] // '', '202=3,204=3', 'G8: cuando se provisiona la activada, las que exact deja fuera ya estan borradas');
}

#--- audit ------------------------------------------------------------------------------
{
	require CNMControl::Audit;
	my $t = base(); my ($p) = xplan($t, [ ab(instances=>{ key=>['eth0'] }) ]);
	my $rows = CNMControl::Audit::audit_delete_rows(plan=>$p, ok=>1, run=>'/x/runs/20261214-1-apply', backup=>{ dir=>'/x/b' }, origin=>'-f', user=>'root', t0=>1, t1=>2);
	is($rows->[0]{descr}, 'cnm-control borra metric srv-01.local traffic_mibii_if', 'auditoria: el equipo y el subtipo');
}

done_testing();
