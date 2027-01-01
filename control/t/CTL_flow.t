#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the whole flow read -> plan -> apply -> plan again, with an in-memory fake
# database and a fake provisioning engine. It runs all the Perl code of the kinds; it does
# NOT test the SQL against MariaDB nor the real engine: that is measured on a test appliance.
#
#   cd /opt/cnm/control && perl t/CTL_flow.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use Digest::MD5;
use Storable qw(dclone);
use CNMControl::Core qw(validate_state make_plan apply_plan);
use CNMControl::Kind::Device;
use CNMControl::Export;
use CNMControl::Instances;
use CNMControl::Profile qw(check_profile parse_inventory expand);
use JSON;

#--- Fake database ----------------------------------------------------------------
package FakeDBH;
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub _take { my ($b,$n)=@_; return splice(@$b,0,$n); }
sub _at { my $t=shift; return (@{$t->{at}||[]}, map { +{ monitor=>$_, mname=>$t->{alert_type}{$_}, cause=>"C:$_", expr=>'v1>0', severity=>1, wsize=>0 } } sort keys %{$t->{alert_type}||{}}); }
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my $slice = $attr && $attr->{Slice};
	my @r;
	if    ($q =~ /^SELECT id_profile,profile_name FROM profiles_snmpv3$/) { @r = map { [ $_, $t->{v3}{$_} ] } sort keys %{$t->{v3}||{}}; }
	elsif ($q =~ /^SELECT monitor,lapse,cfg,port,description FROM cfg_monitor$/)   { @r = map { my $v=$t->{cfg_monitor}{$_}; ref($v) ? [$_, $v->{lapse}, $v->{cfg}, $v->{port}, $v->{description}] : [$_, $v, 1, 0, undef] } keys %{$t->{cfg_monitor}}; }
	elsif ($q =~ /^SELECT subtype,lapse,cfg,esp,descr FROM cfg_monitor_snmp$/) { @r = map { [ $_, @{$t->{cfg_snmp}{$_}} ] } keys %{$t->{cfg_snmp}||{}}; }
	elsif ($q =~ /^SELECT a\.subtype,a\.lapse,a\.cfg,a\.params,a\.script,s\.script,a\.iptab,a\.description FROM cfg_monitor_agent a LEFT JOIN cfg_monitor_agent_script s ON s\.script=a\.script$/) {
		@r = map { my $a=$t->{cfg_agent}{$_}; [ $_, $a->{lapse}, $a->{cfg}, $a->{params}, $a->{script}, ($a->{no_script} ? undef : $a->{script}), (exists $a->{iptab} ? $a->{iptab} : 1), $a->{description} ] } keys %{$t->{cfg_agent}||{}}; }
	elsif ($q =~ /^SELECT DISTINCT b\.id_dev,c\.type FROM device2credential b JOIN credentials c ON c\.id_credential=b\.id_credential WHERE b\.id_dev IN/) {
		my %i=map{$_=>1}@b; push @{$t->{cred_reads}}, $q; @r = map { my $d=$_; map { [ $d, $_ ] } @{$t->{creds}{$d}} } grep { $i{$_} } keys %{$t->{creds}||{}}; }
	elsif ($q =~ /^SELECT id_dev,version FROM devices WHERE id_dev IN/) { my %i=map{$_=>1}@b; @r = map { [ $_->{id_dev}, $_->{version} ] } grep { $i{$_->{id_dev}} } @{$t->{devices}}; }
	elsif ($q =~ /^SELECT monitor,mname FROM alert_type WHERE monitor IN/) { my %i=map{$_=>1}@b; @r = map { [ $_->{monitor}, $_->{mname} ] } grep { $i{$_->{monitor}} } FakeDBH::_at($t); }
	# Copies of xagent (0051): cfg_agent as hashes; sparams, cfg_script_param per script; mparam, cfg_monitor_param
	elsif ($q =~ /^SELECT subtype,script,cfg,class,apptype,items,description,lapse FROM cfg_monitor_agent WHERE subtype IN/) { my %i=map{$_=>1}@b;
		@r = map { my $a=$t->{cfg_agent}{$_}; +{ subtype=>$_, map { $_=>$a->{$_} } qw(script cfg class apptype items description lapse) } } grep { $i{$_} } sort keys %{$t->{cfg_agent}||{}}; }
	elsif ($q =~ /^SELECT hparam,script,position,prefix,descr,value,param_type FROM cfg_script_param WHERE script IN/) { my %i=map{$_=>1}@b;
		@r = map { my $sc=$_; map { +{ %$_, script=>$sc } } sort { $a->{position} <=> $b->{position} } @{$t->{sparams}{$sc}} } grep { $i{$_} } sort keys %{$t->{sparams}||{}}; }
	elsif ($q =~ /^SELECT subtype,script,description,params FROM cfg_monitor_agent WHERE custom=1 AND script IN/) { my %i=map{$_=>1}@b;
		@r = map { my $a=$t->{cfg_agent}{$_}; +{ subtype=>$_, map { $_=>$a->{$_} } qw(script description params) } } grep { my $a=$t->{cfg_agent}{$_}; (($a->{custom}//0)==1) && $i{$a->{script}//''} } sort keys %{$t->{cfg_agent}||{}}; }
	elsif ($q =~ /^SELECT DISTINCT id_ref FROM tips WHERE tip_class=1 AND id_ref IN/) { my %i=map{$_=>1}@b; @r = map { [ $_ ] } grep { $i{$_} } sort keys %{$t->{otips}||{}}; }
	elsif ($q =~ /^SELECT id_cfg_monitor_param,hparam,subtype,enable,value FROM cfg_monitor_param WHERE type='xagent' AND subtype IN/) { my %i=map{$_=>1}@b; @r = map { +{ %$_ } } grep { $i{$_->{subtype}} } @{$t->{mparam}||[]}; }
	elsif ($q =~ /^SELECT DISTINCT subtype,id_dev FROM metrics WHERE subtype IN/) { my %i=map{$_=>1}@b; my %u=(); $u{"$_->{name}|$_->{id_dev}"}=[ $_->{name}, $_->{id_dev} ] foreach (grep { $i{$_->{name}} } @{$t->{metrics}||[]}); @r = map { $u{$_} } sort keys %u; }
	elsif ($q =~ /^SELECT subtype FROM cfg_monitor_agent WHERE subtype IN/) { my %i=map{$_=>1}@b; @r = map { [ $_ ] } grep { $i{$_} } sort keys %{$t->{cfg_agent}||{}}; }
	# Own metrics (0050): cfg_monitor as hashes; ltips, the documentation of latency
	elsif ($q =~ /^SELECT monitor,params,items,mtype,vlabel,module,itil_type,top_value,mode,severity,apptype,cfg FROM cfg_monitor WHERE monitor IN/) { my %i=map{$_=>1}@b;
		@r = map { my $v=$t->{cfg_monitor}{$_}; +{ monitor=>$_, (ref($v) ? %$v : (cfg=>1)) } } grep { $i{$_} } sort keys %{$t->{cfg_monitor}}; }
	elsif ($q =~ /^SELECT id_ref,descr FROM tips WHERE tip_type='latency' AND tip_class=1 AND id_ref IN/) { my %i=map{$_=>1}@b; @r = map { [ $_, $t->{ltips}{$_} ] } grep { $i{$_} } sort keys %{$t->{ltips}||{}}; }
	elsif ($q =~ /^SELECT monitor,subtype,description,params,severity,apptype FROM cfg_monitor WHERE cfg=1 AND custom=1 AND subtype IN/) { my %i=map{$_=>1}@b;
		@r = map { my $v=$t->{cfg_monitor}{$_}; +{ monitor=>$_, map { $_=>$v->{$_} } qw(subtype description params severity apptype) } }
			  grep { my $v=$t->{cfg_monitor}{$_}; ref($v) && (($v->{cfg}//'') eq '1') && (($v->{custom}//'') eq '1') && $i{$v->{subtype}//''} } sort keys %{$t->{cfg_monitor}}; }
	elsif ($q =~ /^SELECT monitor FROM cfg_monitor WHERE monitor IN/) { my %i=map{$_=>1}@b; @r = map { [ $_ ] } grep { $i{$_} } sort keys %{$t->{cfg_monitor}}; }
	elsif ($q =~ /^SELECT DISTINCT mname,id_dev FROM prov_template_metrics2iid WHERE status=0 AND mname IN/) { my %i=map{$_=>1}@b; my %u=();
		foreach my $tm (@{$t->{tpl}||[]}) { foreach my $x (@{$tm->{rows}}) { $u{"$x->{mname}|$tm->{id_dev}"}=[ $x->{mname}, $tm->{id_dev} ] if ($i{$x->{mname}} && ("$x->{status}" eq '0')); } }
		@r = map { $u{$_} } sort keys %u; }
	# Monitors (0049): alert_type as a list of rows in at; the old alert_type hash (monitor => mname) too
	elsif ($q =~ /^SELECT monitor,mname,cause FROM alert_type WHERE mname IN/) { my %i=map{$_=>1}@b; @r = map { [ $_->{monitor}, $_->{mname}, $_->{cause} ] } grep { $i{$_->{mname}} } FakeDBH::_at($t); }
	elsif ($q =~ /^SELECT monitor,cause,expr,severity,wsize,mname FROM alert_type WHERE (mname|monitor) IN/) { my $f=$1; my %i=map{$_=>1}@b; @r = map { +{ %$_ } } grep { $i{$_->{$f}} } FakeDBH::_at($t); }
	elsif ($q =~ /^SELECT monitor FROM alert_type WHERE monitor IN/) { my %i=map{$_=>1}@b; @r = map { [ $_->{monitor} ] } grep { $i{$_->{monitor}} } FakeDBH::_at($t); }
	elsif ($q =~ /^SELECT watch,COUNT\(\*\),COUNT\(DISTINCT id_dev\) FROM metrics WHERE watch IN/) { my %i=map{$_=>1}@b; my %n=(); my %d=();
		foreach my $m (grep { defined $_->{watch} && $i{$_->{watch}} } @{$t->{metrics}}) { $n{$m->{watch}}++; $d{$m->{watch}}{$m->{id_dev}}=1; }
		@r = map { [ $_, $n{$_}, scalar(keys %{$d{$_}}) ] } sort keys %n; }
	elsif ($q =~ /^SELECT subtype,class,apptype,items,(descr|description AS descr),custom FROM (cfg_monitor_snmp|cfg_monitor_agent) WHERE subtype IN/) { my %i=map{$_=>1}@b;
		@r = map { +{ subtype=>$_, %{$t->{sinfo}{$_}} } } grep { $i{$_} } sort keys %{$t->{sinfo}||{}}; }
	elsif ($q =~ /FROM cfg_host_types/)                        { @r = map { [$_] } @{$t->{types}}; }
	elsif ($q =~ /^SELECT id_cfg_op,descr FROM cfg_organizational_profile$/) { my $i=0; @r = map { [ ++$i, $_ ] } @{$t->{orgp} || ['Global']}; }
	elsif ($q =~ /^SELECT id_dev,id_cfg_op FROM cfg_devices2organizational_profile WHERE id_dev IN/) { my %i=map{$_=>1}@b;
		@r = map { [ @$_[0,1] ] } grep { $i{$_->[0]} } @{$t->{d2op} || []}; }
	elsif ($q =~ /SELECT id FROM devices_custom_types WHERE tipo=3/)  { @r = (); }	# 0069: no list fields
	elsif ($q =~ /SELECT id,descr(,tipo)? FROM devices_custom_types/)  { my $i=0; @r = map { [++$i, $_, 0] } @{$t->{fields}}; }	# 0069: with its tipo (short)
	elsif ($q =~ /FROM devices_custom_data WHERE id_dev IN/)   { my %i=map{$_=>1}@b; my $n=0; my %col=map { uc($_) => 'columna'.++$n } @{$t->{fields}};
		foreach my $d (grep { $i{$_->{id_dev}} } @{$t->{devices}}) {
			my $c=$t->{custom}{$d->{ip}} or next;
			push @r, { id_dev=>$d->{id_dev}, map { ($col{$_} => $c->{$_}) } keys %$c }; } }
	elsif ($q =~ /FROM cfg_views WHERE cid=\? AND name=\?/)    { @r = grep { $_->{cid} eq $b[0] && lc($_->{name}) eq lc($b[1]) } @{$t->{views}}; }
	elsif ($q =~ /SELECT DISTINCT cid_ip FROM cfg_views WHERE cid=\?/) { my %u=(); @r = map { [$_] } grep { !$u{$_}++ }
		map { $_->{cid_ip} } grep { $_->{cid} eq $b[0] && $_->{cid_ip} ne '' && $_->{cid_ip} ne '127.0.0.1' } @{$t->{views}}; }
	elsif ($q =~ /FROM cfg_views2views WHERE cid_view=\? AND cid_subview=\?/) { @r = map { [$_->[0],$_->[1]] } @{$t->{v2v}||[]}; }
	elsif ($q =~ /^SELECT id_cfg_view,name,cid,cid_ip,live_metric FROM cfg_views WHERE id_cfg_view IN \(/) { my %i=map{$_=>1}@b;
		@r = map { +{ id_cfg_view=>$_->{id_cfg_view}, name=>$_->{name}, cid=>$_->{cid}, cid_ip=>$_->{cid_ip}, live_metric=>($_->{live_metric}//0) } } grep { $i{$_->{id_cfg_view}} } @{$t->{views}}; }
	elsif ($q =~ /SELECT id_cfg_view,name FROM cfg_views WHERE cid=\?/) { @r = map { [$_->{id_cfg_view},$_->{name}] } grep { $_->{cid} eq $b[0] } @{$t->{views}}; }
	elsif ($q =~ /SELECT id_cfg_view FROM cfg_views2views WHERE id_cfg_subview=\? AND cid_subview=\? FOR UPDATE/) { @r = map { [$_->[0]] } grep { $_->[1]==$b[0] } @{$t->{v2v}||[]}; }
	elsif ($q =~ /SELECT id_user,login_name FROM cfg_user2view WHERE id_cfg_view=\?/) { @r = map { [$_->[2],$_->[1]] } grep { $_->[0]==$b[0] } @{$t->{u2v}||[]}; }
	elsif ($q =~ /SELECT name FROM cfg_views_types/)           { @r = map { [$_] } @{$t->{view_types}||[]}; }
	elsif ($q =~ /FROM devices WHERE ip IN/)                   { my %i=map{$_=>1}@b; @r = grep { $i{$_->{ip}} } @{$t->{devices}}; }
	elsif ($q =~ /FROM devices WHERE LOWER\(name\) IN/)         { my %i=map{$_=>1}@b; @r = grep { $i{lc $_->{name}} } @{$t->{devices}}; }
	elsif ($q =~ /SELECT id_dev,name,c_label FROM metrics WHERE id_dev IN/) { my %i=map{$_=>1}@b;
		@r = map { [ $_->{id_dev}, $_->{name}, $_->{c_label} ] } grep { $i{$_->{id_dev}} && defined $_->{c_label} && $_->{c_label} ne '' } @{$t->{metrics}}; }
	elsif ($q =~ /FROM devices WHERE LOWER\(CONCAT/)           { my %i=map{$_=>1}@b; @r = grep { $i{lc "$_->{name}.$_->{domain}"} } @{$t->{devices}}; }
	elsif ($q =~ /FROM metrics WHERE id_dev IN \(([?,]+)\) AND name IN/) { my $n=($1=~tr/?//); my %d=map{$_=>1} _take(\@b,$n); my %m=map{$_=>1}@b;
		@r = grep { $d{$_->{id_dev}} && $m{$_->{name}} } @{$t->{metrics}}; }
	elsif ($q =~ /FROM prov_template_metrics t JOIN prov_template_metrics2iid i ON i\.id_template_metric=t\.id_template_metric WHERE t\.id_dev IN \(([?,]+)\) AND t\.subtype IN/) {
		my $n=($1=~tr/?//); my %d=map{$_=>1} _take(\@b,$n); my %su=map{$_=>1}@b;
		foreach my $tm (grep { $d{$_->{id_dev}} && $su{$_->{subtype}} } @{$t->{tpl}||[]}) {
			push @r, map { { id_dev=>$tm->{id_dev}, subtype=>$tm->{subtype}, iid=>$_->{iid}, label=>$_->{label}, status=>$_->{status}, watch=>$_->{watch}, mname=>$_->{mname} } } @{$tm->{rows}};
		} }
	elsif ($q =~ /^SELECT t\.type,t\.subtype,i\.iid,i\.label,i\.status,i\.watch,i\.mname FROM prov_template_metrics t JOIN prov_template_metrics2iid i ON i\.id_template_metric=t\.id_template_metric WHERE t\.id_dev=\?$/) {
		foreach my $tm (grep { $_->{id_dev}==$b[0] } @{$t->{tpl}||[]}) {
			push @r, map { +{ type=>($tm->{type} || 'snmp'), subtype=>$tm->{subtype}, iid=>$_->{iid}, label=>$_->{label}, status=>$_->{status}, watch=>$_->{watch}, mname=>$_->{mname} } } @{$tm->{rows}}; } }
	elsif ($q =~ /^SELECT name,c_label FROM metrics WHERE id_dev=\? AND c_label IS NOT NULL AND c_label<>''$/) {
		@r = map { [ $_->{name}, $_->{c_label} ] } grep { $_->{id_dev}==$b[0] && defined $_->{c_label} && $_->{c_label} ne '' } @{$t->{metrics}}; }
	elsif ($q =~ /^SELECT DISTINCT id_dev FROM cfg_app2device WHERE id_dev IN/) { my %i=map{$_=>1}@b; @r = map { [$_] } grep { $i{$_} && $t->{apps}{$_} } keys %{$t->{apps}||{}}; }
	elsif ($q =~ /FROM prov_default_metrics2device WHERE id_dev IN/) { my %i=map{$_=>1}@b;
		foreach my $d (grep { $i{$_} } keys %{$t->{assist}||{}}) { push @r, [ $d, $_, 1 ] foreach (keys %{$t->{assist}{$d}}); } }
	elsif ($q =~ /FROM cfg_views2metrics WHERE id_metric IN/)  { my %m=map{$_=>1}@b;
		@r = map { [$_->[0],$_->[1]] } grep { $m{$_->[1]} } @{$t->{v2m}}; }
	# Responses to alerts (0052): notif, n2t, n2a, n2d, tr (transports), mapps (applications)
	elsif ($q eq 'SELECT monitor,cause,mname,expr,severity,hide FROM alert_type') { @r = map { +{ monitor=>$_->{monitor}, cause=>$_->{cause}, mname=>$_->{mname}, expr=>$_->{expr}, severity=>$_->{severity}, hide=>0 } } FakeDBH::_at($t); }
	elsif ($q eq 'SELECT monitor,description,severity,cfg FROM cfg_monitor') { @r = map { my $v=$t->{cfg_monitor}{$_}; +{ monitor=>$_, (ref($v) ? (description=>$v->{description}, severity=>$v->{severity}, cfg=>$v->{cfg}) : (cfg=>1, severity=>1)) } } sort keys %{$t->{cfg_monitor}}; }
	elsif ($q =~ /^SELECT id_cfg_notification,monitor,name,severity,type,type_app,type_run,type_mwatch,wsize,template,title_template FROM cfg_notifications WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; @r = map { +{ %$_ } } grep { $i{$_->{id_cfg_notification}} } @{$t->{notif}||[]}; }
	elsif ($q eq 'SELECT id_cfg_notification,monitor,name,severity,type,type_app,type_run,type_mwatch,wsize,template,title_template FROM cfg_notifications WHERE monitor=? AND name=?') { @r = map { +{ %$_ } } grep { $_->{monitor} eq $b[0] && lc($_->{name}) eq lc($b[1]) } @{$t->{notif}||[]}; }
	elsif ($q eq 'SELECT id_cfg_notification,monitor FROM cfg_notifications WHERE name=? AND monitor<>?') { @r = map { +{ id_cfg_notification=>$_->{id_cfg_notification}, monitor=>$_->{monitor} } } grep { lc($_->{name}) eq lc($b[0]) && $_->{monitor} ne $b[1] } @{$t->{notif}||[]}; }
	elsif ($q =~ /^SELECT id_cfg_notification,id_register_transport FROM cfg_notification2transport WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; @r = map { [ @$_ ] } grep { $i{$_->[0]} } @{$t->{n2t}||[]}; }
	elsif ($q =~ /^SELECT id_cfg_notification,id_monitor_app FROM cfg_notification2app WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; @r = map { [ @$_ ] } grep { $i{$_->[0]} } @{$t->{n2a}||[]}; }
	elsif ($q =~ /^SELECT id_cfg_notification,id_device,iid,hiid,mname FROM cfg_notification2device WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b;
		@r = map { [ $_->{nid}, $_->{dev}, $_->{iid}, $_->{hiid}, $_->{mname} ] } grep { $i{$_->{nid}} } @{$t->{n2d}||[]}; }
	elsif ($q eq 'SELECT hiid,mname FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=?') {
		@r = map { [ $_->{hiid}, $_->{mname} ] } grep { $_->{nid}==$b[0] && $_->{dev}==$b[1] } @{$t->{n2d}||[]}; }
	elsif ($q eq 'SELECT id_register_transport,id_notification_type,name FROM cfg_register_transports') { @r = map { +{ %$_ } } @{$t->{tr}||[]}; }
	elsif ($q =~ /^SELECT a\.id_monitor_app,a\.name,a\.script,s\.script AS script_ok FROM cfg_monitor_apps a/) { @r = map { +{ %$_ } } @{$t->{mapps}||[]}; }
	elsif ($q =~ /^SELECT DISTINCT b\.id_dev,b\.subtype,c\.iid,c\.hiid,c\.mname,c\.label,c\.watch FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE c\.status=0 AND b\.id_dev IN \(([?,]+)\) AND \(c\.watch IN \(([?,]+)\) OR b\.subtype IN \(([?,]+)\)\)$/) {
		my ($nd,$nm)=(($1=~tr/?//),($2=~tr/?//)); my %d=map{$_=>1} splice(@b,0,$nd); my %m=map{$_=>1} splice(@b,0,$nm);
		foreach my $tm (grep { $d{$_->{id_dev}} } @{$t->{tpl}||[]}) { push @r, map { +{ id_dev=>$tm->{id_dev}, subtype=>$tm->{subtype}, iid=>$_->{iid}, hiid=>$_->{hiid}, mname=>$_->{mname}, label=>$_->{label}, watch=>$_->{watch} } }
			grep { "$_->{status}" eq '0' && ($m{$_->{watch}//''} || $m{$tm->{subtype}}) } @{$tm->{rows}}; } }
	elsif ($q =~ /^SELECT DISTINCT b\.subtype,c\.iid,c\.hiid,c\.mname,c\.label,c\.watch FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE c\.status=0 AND b\.id_dev=\? AND \(c\.watch=\? OR b\.subtype=\?\) ORDER BY c\.mname$/) {
		foreach my $tm (grep { $_->{id_dev}==$b[0] } @{$t->{tpl}||[]}) { push @r, map { +{ subtype=>$tm->{subtype}, iid=>$_->{iid}, hiid=>$_->{hiid}, mname=>$_->{mname}, label=>$_->{label}, watch=>$_->{watch} } } grep { "$_->{status}" eq '0' && ((($_->{watch}//'') eq $b[1]) || ($tm->{subtype} eq $b[2])) } @{$tm->{rows}}; }
		@r = sort { $a->{mname} cmp $b->{mname} } @r; }
	else { die "query not simulated: $q"; }
	return [ map { $slice ? {%$_} : $_ } @r ];
}
sub selectcol_arrayref {
my ($s,$q,$attr,$v)=@_; my $t=$s->{t};
	if ($q =~ /^SELECT o\.descr FROM cfg_devices2organizational_profile d JOIN cfg_organizational_profile o ON o\.id_cfg_op=d\.id_cfg_op WHERE d\.id_dev=\?$/) {
		my @n = @{$t->{orgp} || ['Global']}; return [ map { $n[$_->[1]-1] } grep { $_->[0]==$v } @{$t->{d2op}||[]} ]; }
	return [ map { $_->{id_dev} } grep { $_->{ip} eq $v } @{$t->{devices}} ] if ($q =~ /WHERE ip=\?/);
	return [ map { $_->{id_dev} } grep { lc("$_->{name}.$_->{domain}") eq $v } @{$t->{devices}} ];
}
sub selectrow_hashref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t};
	if ($q =~ /FROM devices WHERE ip=\?/) { my ($d)=grep { $_->{ip} eq $b[0] } @{$t->{devices}}; return $d; }
	if ($q =~ /FROM metrics WHERE id_dev=\? AND name=\?/) { my ($m)=grep { $_->{id_dev}==$b[0] && $_->{name} eq $b[1] } @{$t->{metrics}}; return $m; }
	if ($q =~ /SELECT ip,name,domain,type,critic,geodata,status,version,community FROM devices WHERE id_dev=\? FOR UPDATE/) { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}};
		return $d ? { map { $_=>$d->{$_} } qw(ip name domain type critic geodata status version community) } : undef; }
	if ($q =~ /^SELECT id_dev,name,domain,ip,type,critic,status,version FROM devices WHERE id_dev=\?$/) { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}};
		return $d ? { map { $_=>$d->{$_} } qw(id_dev name domain ip type critic status version) } : undef; }
	if ($q =~ /^SELECT \* FROM devices_custom_data WHERE id_dev=\?$/) { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}};
		my $c=$t->{custom}{$d->{ip}} or return undef; my $n=0; my %col=map { uc($_) => 'columna'.++$n } @{$t->{fields}};
		return { id_dev=>$b[0], map { ($col{$_} => $c->{$_}) } keys %$c }; }
	if ($q =~ /SELECT \* FROM devices_custom_data WHERE id_dev=\? FOR UPDATE/) { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}};
		my $c=$t->{custom}{$d->{ip}} or return undef; my $n=0; my %col=map { uc($_) => 'columna'.++$n } @{$t->{fields}};
		return { id_dev=>$b[0], map { ($col{$_} => $c->{$_}) } keys %$c }; }
	if ($q eq 'SELECT name FROM cfg_views WHERE id_cfg_view=? AND cid=? AND cid_ip=? FOR UPDATE') { my ($v)=grep { $_->{id_cfg_view}==$b[0] } @{$t->{views}}; return $v ? { name=>$v->{name} } : undef; }
	if ($q =~ /SELECT type,itil_type,global FROM cfg_views WHERE id_cfg_view=\? AND cid=\? AND cid_ip=\? FOR UPDATE/) {
		my ($v)=grep { $_->{id_cfg_view}==$b[0] } @{$t->{views}}; return $v ? { map { $_=>$v->{$_} } qw(type itil_type global) } : undef; }
	if ($q =~ /SELECT name,domain,ip,version,community FROM devices WHERE id_dev=\?/) { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}};
		return $d ? { map { $_=>$d->{$_} } qw(name domain ip version community) } : undef; }
	if ($q =~ /SELECT id_cfg_view,cid,cid_ip FROM cfg_views WHERE id_cfg_view=\?/) { my ($v)=grep { $_->{id_cfg_view}==$b[0] } @{$t->{views}};
		return $v ? { map { $_=>$v->{$_} } qw(id_cfg_view cid cid_ip) } : undef; }
	if ($q =~ /FROM cfg_users WHERE login_name=\?/) { my ($u)=grep { lc($_->{login_name}) eq lc($b[0]) } @{$t->{users}||[]}; return $u ? {%$u} : undef; }
	if ($q =~ /SELECT id_cfg_view,cid,cid_ip FROM cfg_views WHERE cid=\? AND name=\?/) {
		my ($v)=grep { $_->{cid} eq $b[0] && lc($_->{name}) eq lc($b[1]) } @{$t->{views}}; return $v ? { map { $_=>$v->{$_} } qw(id_cfg_view cid cid_ip) } : undef; }
	die "query not simulated: $q";
}
sub selectrow_array {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; my $v=$b[0];
	return ($t->{last_id}) if ($q =~ /LAST_INSERT_ID/);
	return (scalar(grep { $_->{cid} eq $b[0] && lc($_->{name}) eq lc($b[1]) && $_->{id_cfg_view}!=$b[2] } @{$t->{views}})) if ($q eq 'SELECT COUNT(*) FROM cfg_views WHERE cid=? AND name=? AND id_cfg_view<>?');
	if ($q eq 'SELECT id_alert_type FROM alert_type WHERE monitor=?') { my @a = FakeDBH::_at($t); my ($i) = grep { $a[$_]{monitor} eq $b[0] } 0..$#a; return defined $i ? (1000+$i) : (); }
	return (scalar(grep { $_->{monitor} eq $b[0] && lc($_->{name}) eq lc($b[1]) } @{$t->{notif}||[]})) if ($q eq 'SELECT COUNT(*) FROM cfg_notifications WHERE monitor=? AND name=?');
	return (scalar(grep { $_->{id_cfg_notification}==$b[0] } @{$t->{notif}||[]})) if ($q eq 'SELECT COUNT(*) FROM cfg_notifications WHERE id_cfg_notification=?');
	return (scalar(grep { $_->{nid}==$b[0] && $_->{dev}==$b[1] } @{$t->{n2d}||[]})) if ($q eq 'SELECT COUNT(*) FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=?');
	if ($q eq 'SELECT status FROM devices WHERE id_dev=?') { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}}; return $d ? ($d->{status} // 0) : (); }
	return (scalar(grep { $_->{monitor} eq $b[0] } FakeDBH::_at($t))) if ($q =~ /^SELECT COUNT\(\*\) FROM alert_type WHERE monitor=\?$/);
	return (exists $t->{cfg_monitor}{$b[0]} ? 1 : 0) if ($q =~ /^SELECT COUNT\(\*\) FROM cfg_monitor WHERE monitor=\?$/);
	return (exists $t->{cfg_agent}{$b[0]} ? 1 : 0) if ($q =~ /^SELECT COUNT\(\*\) FROM cfg_monitor_agent WHERE subtype=\?$/);
	if ($q =~ /^SELECT p\.profile_name FROM devices d JOIN profiles_snmpv3 p ON p\.id_profile=d\.community WHERE d\.id_dev=\?$/) {
		my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}}; my $n=($t->{v3}||{})->{$d->{community}}; return defined $n ? ($n) : (); }
	return (scalar(grep { $_->{ip} eq $b[0] } @{$t->{devices}})) if ($q =~ /^SELECT COUNT\(\*\) FROM devices WHERE ip=\?$/);
	return (scalar(grep { lc("$_->{name}.$_->{domain}") eq $b[0] && $_->{id_dev}!=$b[1] } @{$t->{devices}})) if ($q =~ /^SELECT COUNT\(\*\) FROM devices WHERE LOWER\(CONCAT\(name,'\.',domain\)\)=\? AND id_dev<>\?$/);
	return (scalar(keys %{$t->{assist}{$b[0]}||{}})) if ($q =~ /^SELECT COUNT\(\*\) FROM prov_default_metrics2device WHERE id_dev=\?$/);
	if ($q =~ /^SELECT id_template_metric FROM prov_template_metrics WHERE id_dev=\? AND subtype=\? AND id_dest=\?$/) {
		my ($tm)=grep { $_->{id_dev}==$b[0] && $_->{subtype} eq $b[1] } @{$t->{tpl}||[]}; return $tm ? ($tm->{id_template_metric}) : (); }
	if ($q =~ /^SELECT COUNT\(\*\) FROM prov_template_metrics2iid WHERE id_template_metric=\? AND hiid=\?$/) {
		my ($tm)=grep { $_->{id_template_metric}==$b[0] } @{$t->{tpl}||[]}; return (scalar(grep { $_->{hiid} eq $b[1] } @{$tm->{rows}})); }
	if ($q =~ /FROM cnm\.cfg_cnms/) { die "sin permiso sobre cnm" if ($t->{cnm_denied}); return (scalar(grep { $_->[0] eq $b[0] && $_->[1] eq $b[1] } @{$t->{cnms}||[]})); }
	if ($q =~ /id_cfg_subview\) FROM cfg_views2views/) { my %u=map { $_->[1]=>1 } grep { $_->[0]==$v } @{$t->{v2v}||[]}; return scalar(keys %u); }
	my %u=map { $_->[1]=>1 } grep { $_->[0]==$v } @{$t->{v2m}}; return scalar(keys %u);
}
sub do {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	die "simulated failure" if ($t->{fail_do} && $q =~ /$t->{fail_do}/);
	if ($q =~ /^INSERT INTO cfg_monitor_agent \(subtype,class,description,items,vlabel,mode,mtype,top_value,module,nparams,params,params_descr,script,severity,info,cfg,custom,itil_type,get_iid,lapse,include,apptype,id_proxy,proxy,proxy_type,tag,esp,iptab\) SELECT \?,class,\?,items,vlabel,mode,mtype,top_value,module,\?,\?,params_descr,script,severity,info,cfg,1,itil_type,get_iid,lapse,include,apptype,id_proxy,proxy,proxy_type,tag,esp,\? FROM cfg_monitor_agent WHERE subtype=\?$/) {
		my $o = $t->{cfg_agent}{$b[5]}; return '0E0' if (! $o); die "Duplicate entry '$b[0]'" if (exists $t->{cfg_agent}{$b[0]});
		$t->{cfg_agent}{$b[0]} = { %$o, description=>$b[1], nparams=>$b[2], params=>$b[3], iptab=>$b[4], custom=>1 }; return 1; }
	elsif ($q =~ /^UPDATE cfg_monitor_agent SET (.+) WHERE subtype=\?$/) { my @c = map { s/=\?//r } split(/,/,$1); my $id=pop @b; @{$t->{cfg_agent}{$id}}{@c}=@b; }
	elsif ($q =~ /^INSERT INTO cfg_monitor_param \(hparam,script,subtype,type,enable,value\) VALUES \(\?,\?,\?,'xagent',\?,\?\)$/) {
		push @{$t->{mparam}}, { id_cfg_monitor_param=>++$t->{seq_mp}, hparam=>$b[0], script=>$b[1], subtype=>$b[2], enable=>$b[3], value=>$b[4] }; }
	elsif ($q =~ /^UPDATE cfg_monitor_param SET enable=\?,value=\? WHERE id_cfg_monitor_param=\?$/) { my ($m)=grep { $_->{id_cfg_monitor_param}==$b[2] } @{$t->{mparam}}; @$m{qw(enable value)}=@b[0,1]; }
	elsif ($q =~ /^INSERT INTO tips \(descr,id_ref,tip_type,date,name,tip_class\) SELECT descr,\?,tip_type,\?,name,tip_class FROM tips WHERE id_ref=\? AND tip_class=1$/) { $t->{tipdup}{$b[0]}=$b[2]; }
	elsif ($q =~ /^INSERT INTO tips \(descr,id_ref,tip_type,date,name,tip_class\) VALUES \(\?,\?,'agent',\?,\?,1\) ON DUPLICATE KEY UPDATE/) { $t->{atips}{$b[1]}=$b[0]; $t->{atipname}{$b[1]}=$b[3]; }
	elsif ($q =~ /^INSERT INTO cfg_monitor \(monitor,description,port,subtype,params,severity,items,mtype,vlabel,module,top_value,mode,cfg,custom,itil_type,lapse,include,apptype\) VALUES \(\?,\?,\?,\?,\?,\?,\?,\?,\?,\?,\?,\?,1,1,\?,300,0,\?\)$/) {
		die "Duplicate entry '$b[0]'" if (exists $t->{cfg_monitor}{$b[0]});
		my %v; @v{qw(description port subtype params severity items mtype vlabel module top_value mode itil_type apptype)} = @b[1..13];
		$t->{cfg_monitor}{$b[0]} = { %v, cfg=>1, custom=>1, lapse=>300, include=>0 }; }
	elsif ($q =~ /^UPDATE cfg_monitor SET (.+) WHERE monitor=\?$/) { my @c = map { s/=\?//r } split(/,/,$1); my $id=pop @b;
		die "no cfg_monitor $id" if (! ref $t->{cfg_monitor}{$id}); @{$t->{cfg_monitor}{$id}}{@c}=@b; }
	elsif ($q =~ /^INSERT INTO tips \(descr,id_ref,tip_type,date,name,tip_class\) VALUES \(\?,\?,'latency',\?,'CNM-Info',1\) ON DUPLICATE KEY UPDATE/) {
		$t->{ltipsw}{$b[1]} = { descr=>$b[0], date=>$b[2] }; }
	elsif ($q =~ /^INSERT INTO alert_type \(cause,monitor,expr,severity,mname,type,subtype,wsize,class,apptype\) VALUES/) {
		die "Duplicate entry '$b[1]'" if (grep { $_->{monitor} eq $b[1] } FakeDBH::_at($t));
		push @{$t->{at}}, { cause=>$b[0], monitor=>$b[1], expr=>$b[2], severity=>$b[3], mname=>$b[4], type=>$b[5], subtype=>$b[6], wsize=>$b[7], class=>$b[8], apptype=>$b[9] }; }
	elsif ($q =~ /^UPDATE alert_type SET (.+) WHERE monitor=\?$/) { my @c = map { s/=\?//r } split(/,/,$1); my $id=pop @b;
		my ($a)=grep { $_->{monitor} eq $id } @{$t->{at}||[]}; die "no row $id" if (! $a); @$a{@c}=@b; }
	elsif ($q =~ /^INSERT INTO tips \(descr,id_ref,tip_type,date,name,tip_class\) VALUES \(\?,\?,'id_alert_type',\?,'CNM-Info',1\) ON DUPLICATE KEY UPDATE/) {
		$t->{tips}{$b[1]} = { descr=>$b[0], date=>$b[2] }; }
	elsif ($q =~ /^UPDATE metrics SET c_label/) { $_->{c_label}=$b[0] foreach (grep { $_->{id_metric}==$b[1] } @{$t->{metrics}}); }
	elsif ($q eq 'DELETE FROM cfg_views2metrics WHERE id_cfg_view=? AND id_metric=?') { $t->{v2m} = [ grep { !($_->[0]==$b[0] && $_->[1]==$b[1]) } @{$t->{v2m}} ]; }
	elsif ($q =~ /^INSERT IGNORE INTO cfg_views2metrics/) { push @{$t->{v2m}}, [ $b[0],$b[1],$b[2] ] if (! grep { $_->[0]==$b[0] && $_->[1]==$b[1] } @{$t->{v2m}}); }
	elsif ($q =~ /^UPDATE cfg_views SET nmetrics/) { $_->{nmetrics}=$b[0] foreach (grep { $_->{id_cfg_view}==$b[1] } @{$t->{views}}); }
	elsif ($q =~ /^INSERT INTO cfg_views \(name,type,itil_type,ruled,global,cid,cid_ip,internal,live_metric,live_remote,sla\)/) {
		die "Duplicate entry" if (grep { $_->{cid} eq $b[4] && lc($_->{name}) eq lc($b[0]) } @{$t->{views}});
		push @{$t->{views}}, { id_cfg_view=>++$t->{seq_view}, name=>$b[0], type=>$b[1], itil_type=>$b[2], global=>$b[3], cid=>$b[4], cid_ip=>$b[5],
									  ruled=>0, live_metric=>0, sla=>0, nmetrics=>0, nsubviews=>0 };
		$t->{last_id}=$t->{seq_view}; }
	elsif ($q =~ /^DELETE FROM search_store2cfg_views2(metrics|remote_alerts) WHERE id_cfg_view=\?/) { push @{$t->{cleared}}, "$1:$b[0]"; }
	elsif ($q =~ /^DELETE FROM cfg_views2views WHERE id_cfg_view=\? AND id_cfg_subview=\?/) { $t->{v2v} = [ grep { !($_->[0]==$b[0] && $_->[1]==$b[1]) } @{$t->{v2v}||[]} ]; }
	elsif ($q =~ /^INSERT INTO cfg_views2views/) { die "Duplicate entry" if (grep { $_->[0]==$b[0] && $_->[1]==$b[1] } @{$t->{v2v}||[]});
		push @{$t->{v2v}}, [ @b ]; }
	elsif ($q =~ /^DELETE FROM cfg_user2view WHERE id_cfg_view=\? AND cid=\? AND cid_ip=\? AND id_user=\?$/) { $t->{u2v} = [ grep { !($_->[0]==$b[0] && $_->[2]==$b[3]) } @{$t->{u2v}||[]} ]; }
	elsif ($q =~ /^INSERT IGNORE INTO cfg_user2view/) { push @{$t->{u2v}}, [ $b[0], $b[4], $b[1], $b[2], $b[3] ] if (! grep { $_->[0]==$b[0] && $_->[1] eq $b[4] } @{$t->{u2v}||[]}); }
	elsif ($q =~ /^UPDATE cfg_views SET nsubviews/) { $_->{nsubviews}=$b[0] foreach (grep { $_->{id_cfg_view}==$b[1] } @{$t->{views}}); }
	elsif ($q =~ /^UPDATE devices SET (.+) WHERE id_dev=\?$/) { my @c = map { s/=\?//r } split(/,/,$1); my $id=pop @b;
		my ($d)=grep { $_->{id_dev}==$id } @{$t->{devices}}; @$d{@c}=@b; }
	elsif ($q =~ /^UPDATE (alerts|alerts_read) SET critic=\? WHERE id_device=\?$/) { $t->{alert_critic}{"$1:$b[1]"}=$b[0]; }
	elsif ($q =~ /^UPDATE (metrics|prov_template_metrics2iid) SET label=CONCAT\(LEFT\(label,CHAR_LENGTH\(label\)-CHAR_LENGTH\(\?\)\),\?\) WHERE id_dev=\? AND RIGHT\(label,CHAR_LENGTH\(\?\)\)=\?$/) {
		my ($o,$n,$id)=@b; my $l = ($1 eq 'metrics') ? $t->{metrics} : ($t->{tm2iid} ||= []);
		foreach my $m (grep { $_->{id_dev}==$id && defined $_->{label} && lc(substr($_->{label},-length($o))) eq lc($o) } @$l) { substr($m->{label},-length($o)) = $n; } }
	elsif ($q =~ /^UPDATE cfg_remote_alerts2device SET target=\? WHERE target=\?$/) { $_->[1]=$b[0] foreach (grep { $_->[1] eq $b[1] } @{$t->{remote}||[]}); }
	elsif ($q =~ /^UPDATE task2device SET ip=\? WHERE ip=\?$/) { $_->{ip}=$b[0] foreach (grep { $_->{ip} eq $b[1] } @{$t->{tasks}||[]}); }
	elsif ($q =~ /^UPDATE metrics SET watch=\? WHERE id_metric=\?$/) { $_->{watch}=$b[0] foreach (grep { $_->{id_metric}==$b[1] } @{$t->{metrics}}); }
	elsif ($q =~ /^UPDATE prov_template_metrics2iid SET watch=\? WHERE id_dev=\? AND mname=\?$/) { $t->{tpl_watch}{"$b[1]|$b[2]"}=$b[0];
		$_->{watch}=$b[0] foreach (grep { $_->{mname} eq $b[2] } map { @{$_->{rows}} } grep { $_->{id_dev}==$b[1] } @{$t->{tpl}||[]}); }
	elsif ($q =~ /^INSERT INTO prov_template_metrics \(id_dev,lapse,type,subtype,id_dest\) VALUES \(\?,\?,'snmp',\?,\?\)$/) {
		push @{$t->{tpl}}, { id_template_metric=>++$t->{seq_tpl}, id_dev=>$b[0], lapse=>$b[1], subtype=>$b[2], id_dest=>$b[3], rows=>[] }; }
	elsif ($q =~ /^INSERT INTO prov_template_metrics2iid \(id_template_metric,iid,label,status,mname,watch,id_dev,id_dest,hiid\) VALUES \(\?,\?,\?,0,\?,\?,\?,\?,\?\)$/) {
		die "simulated template failure" if ($t->{fail_tpl});
		my ($tm)=grep { $_->{id_template_metric}==$b[0] } @{$t->{tpl}}; push @{$tm->{rows}}, { iid=>$b[1], label=>$b[2], status=>'0', mname=>$b[3], watch=>$b[4], hiid=>$b[7] }; }
	elsif ($q =~ /^UPDATE prov_template_metrics2iid SET status=0(,watch=\?)? WHERE id_template_metric=\? AND hiid=\?$/) {
		my $w = $1 ? shift @b : undef; my ($tm)=grep { $_->{id_template_metric}==$b[0] } @{$t->{tpl}};
		foreach my $x (grep { $_->{hiid} eq $b[1] } @{$tm->{rows}}) { $x->{status}='0'; $x->{watch}=$w if (defined $w); } }
	elsif ($q eq 'DELETE FROM cfg_devices2organizational_profile WHERE id_dev=? AND id_cfg_op=? AND cid=?') {
		$t->{d2op} = [ grep { !($_->[0]==$b[0] && $_->[1]==$b[1] && $_->[2] eq $b[2]) } @{$t->{d2op}||[]} ]; }
	elsif ($q =~ /^INSERT IGNORE INTO cfg_devices2organizational_profile \(id_dev,id_cfg_op,cid\) VALUES \(\?,\?,\?\)$/) {
		push @{$t->{d2op}}, [ @b ] if (! grep { $_->[0]==$b[0] && $_->[1]==$b[1] && $_->[2] eq $b[2] } @{$t->{d2op}||[]}); }
	elsif ($q =~ /^INSERT IGNORE INTO devices_custom_data/) { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}}; $t->{custom}{$d->{ip}} ||= {}; }
	elsif ($q =~ /^UPDATE devices_custom_data SET (columna\d+)='-' WHERE id_dev=\? AND/) { my $c=$1; my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}};
		my $n=0; my %name=map { ('columna'.++$n) => uc($_) } @{$t->{fields}}; my $h=$t->{custom}{$d->{ip}};
		$h->{$name{$c}}='-' if ((! defined $h->{$name{$c}}) || ($h->{$name{$c}} eq '')); }
	elsif ($q =~ /^UPDATE devices_custom_data SET (.+) WHERE id_dev=\?$/) { my @c = map { s/=\?//r } split(/,/,$1); my $id=pop @b;
		my ($d)=grep { $_->{id_dev}==$id } @{$t->{devices}}; my $n=0; my %name=map { ('columna'.++$n) => uc($_) } @{$t->{fields}};
		$t->{custom}{$d->{ip}}{$name{$c[$_]}}=$b[$_] for (0..$#c); }
	elsif ($q =~ /^UPDATE cfg_views SET (.+) WHERE id_cfg_view=\? AND cid=\? AND cid_ip=\?$/) { my @c = map { s/=\?//r } split(/,/,$1);
		my (undef,undef)=(pop @b, pop @b); my $id=pop @b; my ($v)=grep { $_->{id_cfg_view}==$id } @{$t->{views}}; @$v{@c}=@b; }
	elsif ($q eq 'INSERT INTO cfg_notifications (monitor,type,type_app,type_run,type_mwatch,name,id_alert_type,severity,wsize,template,title_template) VALUES (?,?,?,?,?,?,?,?,?,?,?)') {
		my %n; @n{qw(monitor type type_app type_run type_mwatch name id_alert_type severity wsize template title_template)} = @b;
		$n{id_cfg_notification} = ++$t->{seq_notif}; push @{$t->{notif}}, \%n; $t->{last_id}=$t->{seq_notif}; }
	elsif ($q =~ /^UPDATE cfg_notifications SET (.+) WHERE id_cfg_notification=\?$/) { my @c = map { s/=\?//r } split(/,/,$1); my $id=pop @b; my ($n)=grep { $_->{id_cfg_notification}==$id } @{$t->{notif}}; @$n{@c}=@b; }
	elsif ($q eq 'DELETE FROM cfg_notification2transport WHERE id_cfg_notification=?') { $t->{n2t} = [ grep { $_->[0]!=$b[0] } @{$t->{n2t}||[]} ]; }
	elsif ($q eq 'INSERT INTO cfg_notification2transport (id_cfg_notification,id_register_transport) VALUES (?,?)') { push @{$t->{n2t}}, [ @b ]; }
	elsif ($q eq 'INSERT IGNORE INTO cfg_notification2device (id_cfg_notification,id_device,status,iid,hiid,mname) VALUES (?,?,?,?,?,?)') {
		push @{$t->{n2d}}, { nid=>$b[0], dev=>$b[1], status=>$b[2], iid=>$b[3], hiid=>$b[4], mname=>$b[5] }; }
	else { die "do not simulated: $q"; }
	return 1;
}
sub begin_work { $_[0]{saved}=Storable::dclone($_[0]{t}); }
sub commit     { }
sub rollback   { %{$_[0]{t}} = %{$_[0]{saved}}; }

#--- Fake engine ------------------------------------------------------------------
package FakeStore;
sub new { return bless { t=>$_[1], lv=>'info' }, $_[0]; }
sub log_level { my ($s,$l)=@_; $s->{lv}=$l if (defined $l); return $s->{lv}; }
sub store_device_record { my ($s,$dbh,$ip)=@_; die "simulated record failure\n" if ($s->{t}{fail_record});
	push @{$s->{t}{records}}, "$ip:$s->{lv}"; }
sub set_graph_subtables { push @{$_[0]{t}{ws}}, 'subtables'; }
sub store_crawler_work { my ($s,$dbh,$id,$tnow,$cid)=@_;
	if ($s->{t}{fail_ws}) { $s->{err}=1146; $s->{errstr}='simulated work failure'; return undef; }
	push @{$s->{t}{ws}}, "work:$id:$cid"; return 1; }
sub consolidate_work_tables { push @{$_[0]{t}{ws}}, 'consolidate'; }
sub error    { return $_[0]{err} || 0; }
sub errorstr { return $_[0]{errstr} || ''; }
sub get_profiles_snmpv3 { my ($s,$dbh,$ids)=@_; my $id=$ids->[0]; my $p=($s->{t}{v3}||{})->{$id}; return {} if (! $p);
	return { $id => { sec_name=>'u-'.$p, sec_level=>'authPriv', auth_proto=>'SHA', auth_pass=>'CLAVE-AUTH-'.$p, priv_proto=>'AES', priv_pass=>'CLAVE-PRIV-'.$p } }; }
package FakeSNMP;
sub new { return bless { t=>$_[1] }, $_[0]; }
sub store { } sub dbh { }
sub snmp_mib2_system { my ($s,$d)=@_;
	if ("$d->{version}" eq '3') { push @{$s->{t}{mib2_asked}}, "$d->{host_ip}:v3:".($d->{sec_name}//'-').':'.(($d->{auth_pass}//'') ne '' ? 'clave' : 'sinclave');
		@$d{qw(sysdesc sysoid sysloc enterprise)} = ('Linux v3', '.1.3.6.1.4.1.8072', 'CPD', '8072'); return (0,'OK'); }
	push @{$s->{t}{mib2_asked}}, "$d->{host_ip}:v$d->{version}:".($d->{community} eq 'buena' ? 'ok' : 'otra');
	@$d{qw(sysdesc sysoid sysloc enterprise)} = (('** sin respuesta snmp **') x 3, 0);
	return (1,'Timeout') if ($d->{community} ne 'buena');
	@$d{qw(sysdesc sysoid sysloc enterprise mac mac_vendor network switch)} = ("Linux\nx86", '.1.3.6.1.4.1.8072', 'CPD', '8072', 'aa:bb:cc:dd:ee:ff:99', 'ACME', '10.0.0.0', 0);
	return (0, $d->{host_ip} eq '10.0.0.104' ? 'OKTimeout en partes de la MIB' : 'OK'); }
package FakeProv;
sub new { return bless { t=>$_[1], calls=>[], store=>FakeStore->new($_[1]), snmp=>FakeSNMP->new($_[1]) }, $_[0]; }
sub istore { return $_[0]{store}; }
sub get_check_vectors { push @{$_[0]{t}{asst}}, 'vectors'; }
sub reset_check_vectors { push @{$_[0]{t}{asst}}, 'reset'; }
# The assistant is computed with what the device is at that moment: what it offers at its IP
sub prov_device_app_metrics { my ($s,$id)=@_; my $t=$s->{t}; die "simulated assistant failure\n" if ($t->{fail_assist});
	my ($d)=grep { $_->{id_dev}==$id } @{$t->{devices}}; push @{$t->{asst}}, "app:$id:$d->{ip}:$d->{name}";
	$t->{assist}{$id} = $t->{responds}{$d->{ip}} ? { disp_icmp=>1, mon_icmp=>1 } : {}; }
sub snmp { return $_[0]{snmp}; }
sub prov_do_set_device_metric {
my ($s,$in)=@_; my $t=$s->{t}; push @{$s->{calls}}, { %$in };
	if (($in->{init}==11) || ($in->{init}==10)) {
		my $f="$CNMControl::Kind::Device::TMP_WEB/$in->{file}";
		open(my $fh,'<',$f) or die "no CSV $f"; my @l=<$fh>; close $fh; unlink $f;
		chomp(my $h = shift @l); my @hd=split(/&\|&/,$h,-1);
		foreach (@l) { chomp; my @d=split(/&\|&/,$_,-1);
			push @{$t->{devices}}, { id_dev=>++$t->{seq_dev}, name=>$d[0], domain=>$d[1], ip=>$d[2], type=>$d[8], critic=>$d[7], status=>$d[9], community=>$d[10], version=>$d[11] };
			$t->{custom}{$d[2]}{uc $hd[$_]} = ($d[$_] eq '' ? '-' : $d[$_]) for (15..$#hd);
			$t->{csv_orgp}{$d[2]} = $d[12];
			# init=10: the assistant too (what the device offers: ping, and SNMP if it has it)
			if ($in->{init}==10) { my $ip=$d[2]; $t->{apps}{$t->{seq_dev}}=6; $t->{assist}{$t->{seq_dev}} = { ($t->{responds}{$ip} ? (disp_icmp=>1, mon_icmp=>1) : ()),
				(($d[11] ne '0') ? (map { $_=>1 } @{$t->{snmp_offers}{$ip}||[]}) : ()) }; } }
	}
	elsif ($in->{init}==0) {
		# Mode 0: the phase B compares the template with the device (its instances now): it puts
		# the label of the device, adds the new instances inactive and creates the metrics of the
		# active ones; a device that does not answer is skipped
		foreach my $id (split(/,/,$in->{id_dev})) {
			my ($d)=grep { $_->{id_dev}==$id } @{$t->{devices}};
			next if ($t->{snmp_down}{$d->{ip}});
			foreach my $tm (grep { $_->{id_dev}==$id } @{$t->{tpl}||[]}) {
				my $now = $t->{device_inst}{$id}{$tm->{subtype}} || {};
				foreach my $iid (keys %$now) {
					my ($x)=grep { $_->{iid} eq $iid } @{$tm->{rows}};
					if ($x) { $x->{label}=$now->{$iid}; }
					else { push @{$tm->{rows}}, { iid=>$iid, label=>$now->{$iid}, status=>'1', watch=>'0', mname=>"$tm->{subtype}-$iid", hiid=>substr(Digest::MD5::md5_hex($iid),0,20) }; }
				}
				foreach my $x (grep { $_->{status} eq '0' } @{$tm->{rows}}) {
					my ($m)=grep { $_->{id_dev}==$id && $_->{name} eq $x->{mname} } @{$t->{metrics}};
					if ($m) { $m->{watch}=$x->{watch}; }
					else { push @{$t->{metrics}}, { id_metric=>++$t->{seq_met}, id_dev=>$id, name=>$x->{mname}, status=>'0', c_label=>undef, watch=>$x->{watch} }; }
				}
			}
		}
	}
	elsif ($in->{init}==1) {
		foreach my $id (split(/,/,$in->{id_dev})) {
			# Without fast the engine rebuilds the assistant: only what the device offers
			if (! $in->{fast}) { my ($d)=grep { $_->{id_dev}==$id } @{$t->{devices}};
				$t->{assist}{$id} = $t->{responds}{$d->{ip}} ? { disp_icmp=>1, mon_icmp=>1 } : {}; } foreach my $def (split(/,/,$in->{default})) {
			my (undef,undef,$type,$sub)=split(/\./,$def);
			# SNMP: the engine creates it only if the device answers its OID
			my ($d)=grep { $_->{id_dev}==$id } @{$t->{devices}};
			next if (($type eq 'snmp') && ! $t->{snmp_answers}{$d->{ip}}{$sub});
			push @{$t->{metrics}}, { id_metric=>++$t->{seq_met}, id_dev=>$id, name=>$sub, status=>'0', c_label=>undef, watch=>'0' };
			# The engine also writes its template (ProvisionLite.pm:2213): only when a test asks for it
			push @{$t->{tpl}}, { id_template_metric=>++$t->{seq_tpl}, id_dev=>$id, subtype=>$sub, rows=>[ { iid=>'ALL', label=>$sub, status=>'0', watch=>'0', mname=>$sub, hiid=>"h-$sub" } ] } if ($t->{tpl_on_provision}); } }
	}
}

#--- Test -------------------------------------------------------------------------
package main;
$CNMControl::Kind::Device::TMP_WEB = tempdir(CLEANUP=>1);

sub base {
	return { cfg_monitor=>{ disp_icmp=>60, mon_icmp=>300 }, types=>['Router'], fields=>['Proveedor','CNM-METRICS'],
		views=>[ { id_cfg_view=>162, name=>'Tiendas', live_metric=>0, cid=>'default', cid_ip=>'1.1.1.1', nmetrics=>0 } ],
		devices=>[ { id_dev=>12, name=>'tda-00', domain=>'local', ip=>'10.0.0.100', type=>'' } ],
		metrics=>[ { id_metric=>500, id_dev=>12, name=>'disp_icmp', status=>'0', c_label=>'viejo' } ],
		v2m=>[], seq_dev=>12, seq_met=>500, responds=>{ '10.0.0.1'=>1 } };
}
# The instances that a device has now (CNMControl::Engine::discover, simulated)
sub fake_discover { my ($t,$ctx,$id,$sub)=@_; push @{$t->{discovered}}, "$id:$sub";
	my ($d)=grep { $_->{id_dev}==$id } @{$t->{devices}};
	return (undef, 'el dispositivo no responde a la tabla SNMP del subtipo') if ($t->{snmp_down}{$d->{ip}} || ! $t->{device_inst}{$id}{$sub});
	return { %{$t->{device_inst}{$id}{$sub}} }; }
sub ctx { my $t=shift; my $p=FakeProv->new($t); return ({ dbh=>FakeDBH->new($t), cid=>'default', cache=>{}, pending=>{}, provision=>sub { $p },
										  discover=>sub { fake_discover($t,@_) },
										  local_ip=>sub { exists $t->{ip} ? $t->{ip} : '1.1.1.1' } }, $p); }
sub resources {
	my @r=();
	foreach my $d (['tda-00','10.0.0.100'],['tda-01','10.0.0.1'],['tda-02','10.0.0.2']) {
		push @r, { kind=>'view', name=>'Tiendas' },
					{ kind=>'device', name=>$d->[0], domain=>'local', ip=>$d->[1], ($d->[0] eq 'tda-01' ? (fields=>{ proveedor=>'ACME' }) : ()) },
					map { { kind=>'metric', device=>"$d->[0].local", subtype=>$_, c_label=>"$_ $d->[0]", views=>['Tiendas'] } } ('disp_icmp','mon_icmp');
	}
	return { version=>1, resources=>\@r };
}

my $t = base();
my ($bk,$err) = validate_state(resources());
is(scalar(@$err), 0, 'estado valido');
my ($c,$prov) = ctx($t);
my $pl = make_plan($c,$bk);
is(scalar(@{$pl->{errors}}), 0, 'plan sin errores') or diag(join("\n",@{$pl->{errors}}));
my %n=(); $n{"$_->{kind}.$_->{op}"}++ foreach (@{$pl->{actions}});
is_deeply(\%n, { 'device.create'=>2, 'metric.provision'=>5, 'metric.c_label'=>6, 'metric.view+'=>6 },
	'2 altas, 5 provisiones (tda-00 ya tiene disp_icmp), 6 titulos (uno cambia), 6 asociaciones');

my $e = apply_plan($c,$pl);
is(scalar(@$e), 0, 'apply sin errores') or diag(join("\n",@$e));
my @calls = @{$prov->{calls}};
is(scalar(grep { $_->{init}==10 } @calls), 1, 'una sola llamada de alta para todos, con init=10: alta y asistente');
my @p = grep { $_->{init}==1 } @calls;
is(scalar(@p), 2, 'dos llamadas de provision: un grupo por conjunto de subtipos');
ok((grep { $_->{id_dev} eq '13,14' && $_->{default} eq '1.60.latency.disp_icmp,1.300.latency.mon_icmp' && $_->{fast}==1 } @p),
	'los dos nuevos juntos, con los dos subtipos y su lapse, con fast=1: el asistente ya se calculo en el alta');
ok((grep { $_->{id_dev} eq '12' && $_->{default} eq '1.300.latency.mon_icmp' && $_->{fast}==1 } @p), 'el existente solo pide lo que le falta, con fast=1');
my @pa = grep { $_->{op} eq 'provision' } @{$pl->{actions}};
is(scalar(grep { $_->{op} eq 'create' && $_->{text} =~ /\(\+ asistente\)$/ } @{$pl->{actions}}), 2, 'el plan anuncia el asistente en las 2 altas');
is((grep { $_->{id_cfg_view}==162 } @{$t->{views}})[0]{nmetrics}, 6, 'contador de la vista actualizado');
like(join(' ',@{$pl->{warnings}}), qr/tda-00.*no tiene asistente calculado/, 'plan: el existente sin asistente da aviso');
my @aw = @{$c->{apply_warnings}||[]};
is(scalar(@aw), 2, 'tras aplicar: 2 avisos, las 2 metricas del nuevo que no responde');
ok(! grep({ /tda-01/ } @aw) && (grep({ /tda-02.local disp_icmp/ } @aw) == 1), '... de tda-02, no de tda-01 (que si responde)');
ok(! glob("$CNMControl::Kind::Device::TMP_WEB/*"), 'no queda el CSV del alta (ni su temporal)');
is_deeply($t->{custom}{'10.0.0.1'}, { PROVEEDOR=>'ACME' }, 'campo de usuario en el CSV del alta, con el nombre de devices_custom_types');
is_deeply($t->{custom}{'10.0.0.2'}, { PROVEEDOR=>'-' }, 'el otro alta del lote lleva el valor por defecto del motor');

my ($c2) = ctx($t);
my $pl2 = make_plan($c2,$bk);
is(scalar(@{$pl2->{actions}}), 0, 'el plan calculado otra vez sale vacio: ha convergido');
is(scalar(@{$pl2->{warnings}}), 0, '... y sin avisos: los campos de usuario guardados coinciden');

# Plan with errors: a conflicting IP; its metrics' errors are derived and the text says so
my $t4 = base();
my ($bk4) = validate_state({ version=>1, resources=>[
	{ kind=>'view', name=>'Tiendas' },
	{ kind=>'device', name=>'otro', domain=>'local', ip=>'10.0.0.100' },
	map { { kind=>'metric', device=>'otro.local', subtype=>$_, views=>['Tiendas'] } } ('disp_icmp','mon_icmp') ] });
my ($c4) = ctx($t4);
my $pl4 = make_plan($c4,$bk4);
is(scalar(@{$pl4->{errors}}).'+'.scalar(@{$pl4->{derived}}), '1+2', 'IP en conflicto: 1 error y 2 derivados');
my $tx = CNMControl::Core::plan_text($pl4);
like($tx, qr/^  NO SE PUEDE APLICAR: 1 error \(y 2 derivados de el\)/, 'el texto empieza diciendo que no se puede aplicar');
unlike($tx, qr/sin cambios\)/, '... no dice "(sin cambios)"');
like($tx, qr/2 errores mas, derivados de los anteriores; --verbose/, '... y agrupa los derivados');
like(CNMControl::Core::plan_text($pl4,1), qr/\(derivado\).*\n.*\(derivado\)/, 'con --verbose, los lista');

# Failure in the middle of the transaction: c_label and views are rolled back
my $t3 = base(); $t3->{fail_do}='INSERT IGNORE';
my ($c3) = ctx($t3);
my $e3 = apply_plan($c3, make_plan($c3,$bk));
like(join(' ',@$e3), qr/deshecho/, 'error en la transaccion: se informa');
is((grep { $_->{id_metric}==500 } @{$t3->{metrics}})[0]{c_label}, 'viejo', '... y el c_label vuelve a su valor');
is(scalar(@{$t3->{v2m}}), 0, '... y no queda ninguna asociacion');

#=== Views: create with a model view, a parent (new or existing) and users ===========
sub vbase {
	my $t = base();
	push @{$t->{views}}, { id_cfg_view=>170, name=>'Sedes', type=>'Sedes', itil_type=>1, global=>0, ruled=>0, live_metric=>0, sla=>0, cid=>'default', cid_ip=>'1.1.1.1', nsubviews=>1 },
								{ id_cfg_view=>171, name=>'Plantilla', type=>'Sedes', itil_type=>4, global=>1, ruled=>0, live_metric=>0, sla=>0, cid=>'default', cid_ip=>'1.1.1.1' },
								{ id_cfg_view=>172, name=>'Con reglas', type=>'Sedes', itil_type=>1, global=>0, ruled=>1, live_metric=>0, sla=>0, cid=>'default', cid_ip=>'1.1.1.1' };
	$t->{v2v} = [ [170,162,'default','1.1.1.1','default','1.1.1.1'] ];		# Sedes > Tiendas
	$t->{users} = [ { id_user=>1, login_name=>'admin' }, { id_user=>2, login_name=>'noc' }, { id_user=>3, login_name=>'operador1' } ];
	$t->{u2v} = [];
	$t->{view_types} = ['Sedes','General'];
	$t->{cnms} = [ ['default','1.1.1.1'] ];
	$t->{seq_view} = 200;
	return $t;
}
sub vstate { return { version=>1, resources=>[ @_ ] }; }
my @vres = (
	{ kind=>'view', name=>'Sede Madrid', create=>1, like=>'Plantilla', parent=>'Sede Norte', users=>['noc','OPERADOR1'] },	# its parent comes after
	{ kind=>'view', name=>'Sede Norte', create=>1, fields=>{ type=>'general' }, parent=>'Sedes' },
	{ kind=>'view', name=>'tiendas', users=>['noc'] },
	{ kind=>'view', name=>'Sede Madrid' },		# bare reference, as icmp-basic writes it
	{ kind=>'device', name=>'mad-01', domain=>'local', ip=>'10.0.1.1' },
	map { { kind=>'metric', device=>'mad-01.local', subtype=>$_, c_label=>"$_ mad-01", views=>['Sede Madrid'] } } ('disp_icmp','mon_icmp'),
);
my $tv = vbase();
my ($bkv,$errv) = validate_state(vstate(@vres));
is(scalar(@$errv), 0, 'vistas: estado valido; la referencia suelta se funde con la definicion') or diag(join("\n",@$errv));
my ($cv) = ctx($tv);
my $plv = make_plan($cv,$bkv);
is(scalar(@{$plv->{errors}})+scalar(@{$plv->{derived}}), 0, 'vistas: plan sin errores') or diag(join("\n",@{$plv->{errors}},map { "deriv: $_" } @{$plv->{derived}}));
%n=(); $n{"$_->{kind}.$_->{op}"}++ foreach (@{$plv->{actions}});
is_deeply(\%n, { 'view.create'=>2, 'view.parent+'=>2, 'view.user+'=>3, 'device.create'=>1, 'metric.provision'=>2, 'metric.c_label'=>2, 'metric.view+'=>2 },
	'2 vistas nuevas con su padre, 3 usuarios (uno en una vista que ya existe) y las metricas a la vista nueva');
my ($cr) = grep { $_->{op} eq 'create' && ($_->{name}//'') eq 'Sede Madrid' } @{$plv->{actions}};
is_deeply($cr->{fields}, { type=>'Sedes', itil_type=>4, global=>1 }, 'like: type, itil_type y global de la vista modelo');
($cr) = grep { $_->{op} eq 'create' && ($_->{name}//'') eq 'Sede Norte' } @{$plv->{actions}};
is_deeply($cr->{fields}, { type=>'General', itil_type=>1, global=>0 }, 'sin like: el tipo con el nombre de cfg_views_types, itil 1 y global 0');

$e = apply_plan($cv,$plv);
is(scalar(@$e), 0, 'vistas: apply sin errores') or diag(join("\n",@$e));
my %vw = map { $_->{name} => $_ } @{$tv->{views}};
ok($vw{'Sede Madrid'} && $vw{'Sede Norte'}, 'las dos vistas creadas');
is($vw{'Sede Madrid'}{cid_ip}, '1.1.1.1', 'con el cid_ip de /cfg/onm.if');
my %edge = map {; "$_->[0]>$_->[1]" => 1 } @{$tv->{v2v}};
my ($idm,$idn) = ($vw{'Sede Madrid'}{id_cfg_view}, $vw{'Sede Norte'}{id_cfg_view});
ok($edge{"170>$idn"} && $edge{"$idn>$idm"} && (scalar(@{$tv->{v2v}})==3), 'enlaces: Sedes > Norte y Norte > Madrid (un padre cada una)');
is($vw{'Sedes'}{nsubviews}, 2, 'nsubviews del padre: Tiendas y Norte');
is($vw{'Sede Norte'}{nsubviews}, 1, 'nsubviews de la vista nueva que es padre');
is_deeply([ sort map { "$_->[0]:$_->[1]" } @{$tv->{u2v}} ], [ sort ("$idm:noc", "$idm:operador1", "162:noc") ],
	'usuarios con su login_name de cfg_users (OPERADOR1 -> operador1)');
is(scalar(@{$tv->{cleared}}), 4, 'busquedas almacenadas limpiadas al crear, como save() de la consola');
is(scalar(grep { $_->[0]==$idm } @{$tv->{v2m}}), 2, 'las dos metricas en la vista creada en el mismo apply');
is($vw{'Sede Madrid'}{nmetrics}, 2, 'y su contador');
my ($cv2) = ctx($tv);
my $plv2 = make_plan($cv2,$bkv);
is(scalar(@{$plv2->{actions}}).'+'.scalar(@{$plv2->{errors}}), '0+0', 'vistas: el plan calculado otra vez sale vacio');

# Relations exact (B2, 8-dic-2026): users {"exact": [...]} and "parent": null
{
	my ($bx,$ex) = validate_state(vstate({ kind=>'view', name=>'tiendas', users=>{ exact=>['operador1'] } }));
	is(scalar(@$ex), 0, 'users exact: valido') or diag(join("\n",@$ex));
	my ($cx) = ctx($tv); my $px = make_plan($cx,$bx);
	is(join(',', sort map { "$_->{op}:$_->{login}" } @{$px->{actions}}), 'user+:operador1,user-:noc', 'users exact: anade operador1 y quita noc');
	like(CNMControl::Core::plan_text($px), qr/"tiendas" quita el usuario "noc"/, '... y el plan dice a quien quita');
	like(CNMControl::Core::plan_text($px), qr/QUITA: view\.user- en 1/, '... y lo cuenta');
	my $ux = Storable::dclone($tv->{u2v});
	push @{$tv->{u2v}}, [ 162, 'admin', 1, 'default', '1.1.1.1' ];		# someone adds a user between plan and apply
	my $e2 = apply_plan($cx,$px);
	is(scalar(@$e2), 0, 'users exact: apply sin errores') or diag(join("\n",@$e2));
	is_deeply([ sort map { $_->[1] } grep { $_->[0]==162 } @{$tv->{u2v}} ], [ 'admin', 'operador1' ], '... quita solo lo del plan (el anadido despues se queda)');
	my ($cx2) = ctx($tv); my $px2 = make_plan($cx2,$bx);
	is(join(',', map { "$_->{op}:$_->{login}" } @{$px2->{actions}}), 'user-:admin', '... y el plan siguiente lo ve');
	($bx) = validate_state(vstate({ kind=>'view', name=>'tiendas', users=>{ exact=>[] } }));
	($cx) = ctx($tv); $px = make_plan($cx,$bx);
	is(scalar(grep { $_->{op} eq 'user-' } @{$px->{actions}}), 2, 'users exact vacio: quita todos');
	($bx) = validate_state(vstate({ kind=>'view', name=>'tiendas', users=>['noc'] }));
	($cx) = ctx($tv); $px = make_plan($cx,$bx);
	is(scalar(grep { $_->{op} eq 'user-' } @{$px->{actions}}), 0, 'users sin exact: no quita nada (como antes)');
	my (undef,$ev) = validate_state(vstate({ kind=>'view', name=>'tiendas', users=>{ exact=>'noc' } }));
	like(join(' ',@$ev), qr/\{"exact": \[\.\.\.\]\} tiene que llevar una lista/, 'users exact: no es una lista');
	(undef,$ev) = validate_state(vstate({ kind=>'view', name=>'tiendas', users=>{ exact=>['noc'] } }, { kind=>'view', name=>'Tiendas', users=>['operador1'] }));
	like(join(' ',@$ev), qr/'users' distinto en las dos definiciones \(con "exact"/, 'users exact y otra definicion con otros: error');
	$tv->{u2v} = $ux;

	# "parent": null
	($bx,$ex) = validate_state(vstate({ kind=>'view', name=>'Tiendas', parent=>undef }));
	is(scalar(@$ex), 0, 'parent null: valido') or diag(join("\n",@$ex));
	($cx) = ctx($tv); $px = make_plan($cx,$bx);
	is(join(',', map { "$_->{op}" } @{$px->{actions}}), 'parent-', 'parent null: quita su padre');
	like($px->{actions}[0]{text}, qr/"Tiendas" sin padre \(quita "Sedes"\)/, '... y dice cual');
	my $vb = Storable::dclone($tv);
	$e2 = apply_plan($cx,$px);
	is(scalar(@$e2), 0, 'parent null: apply sin errores') or diag(join("\n",@$e2));
	ok(! (grep { $_->[1]==162 } @{$tv->{v2v}}), '... sin enlace a su padre');
	my %vv = map { $_->{name} => $_ } @{$tv->{views}};
	is($vv{'Sedes'}{nsubviews}, scalar(grep { $_->[0]==170 } @{$tv->{v2v}}), '... y el contador del padre al dia');
	($cx2) = ctx($tv); $px2 = make_plan($cx2,$bx);
	is(scalar(@{$px2->{actions}}), 0, 'parent null: el plan siguiente sale vacio');
	%$tv = %{ Storable::dclone($vb) };
	($cx) = ctx($tv); $px = make_plan($cx,$bx);
	push @{$tv->{v2v}}, [ 171, 162, 'default', '1.1.1.1', 'default', '1.1.1.1' ];	# someone adds a parent between plan and apply
	$e2 = apply_plan($cx,$px);
	like(join(' ',@$e2), qr/vista 'Tiendas': sus padres han cambiado desde el plan/, 'parent null: precondicion');
	is(scalar(grep { $_->[1]==162 } @{$tv->{v2v}}), 2, '... y no quita nada');
	%$tv = %{ Storable::dclone($vb) };
	(undef,$ev) = validate_state(vstate({ kind=>'view', name=>'Tiendas', parent=>undef }, { kind=>'view', name=>'Tiendas', parent=>'Sedes' }));
	like(join(' ',@$ev), qr/'parent' distinto en las dos definiciones \(una sin padre\)/, 'parent null y otro padre: error');
}

# 0059: rename a view ("from"), phase 1 of modify
{
	my $tr = Storable::dclone($tv);
	my $vs = sub { return (validate_state(vstate(@_)))[0]; };
	my ($cr) = ctx($tr); my $pr = make_plan($cr, $vs->({ kind=>'view', name=>'Tiendas Sur', from=>'Tiendas', users=>['operador1'] }));
	is(scalar(@{$pr->{errors}}), 0, 'renombrar: sin errores') or diag(join("\n",@{$pr->{errors}}));
	is(join(',', map { $_->{op} } @{$pr->{actions}}), 'rename,user+', 'renombrar: el nombre y, en la misma vista, su usuario');
	like($pr->{actions}[0]{text}, qr/^"Tiendas" -> "Tiendas Sur"$/, '... el plan dice el nombre viejo y el nuevo');
	my $er = apply_plan($cr,$pr);
	is(scalar(@$er), 0, 'renombrar: apply sin errores') or diag(join("\n",@$er));
	my ($v162) = grep { $_->{id_cfg_view}==162 } @{$tr->{views}};
	is($v162->{name}, 'Tiendas Sur', '... la misma vista (mismo id) con el nombre nuevo');
	ok((grep { $_->[0]==162 && $_->[1] eq 'operador1' } @{$tr->{u2v}}), '... y el usuario en ella');
	ok((grep { $_ eq 'metrics:162' } @{$tr->{cleared}||[]}), '... busquedas almacenadas limpiadas, como save() de la consola');
	my ($cr2) = ctx($tr); my $pr2 = make_plan($cr2, $vs->({ kind=>'view', name=>'Tiendas Sur', from=>'Tiendas', users=>['operador1'] }));
	is(scalar(@{$pr2->{actions}}).'/'.scalar(@{$pr2->{errors}}), '0/0', '... el plan repetido: ya esta renombrada, sin cambios');

	($cr2) = ctx($tr); $pr2 = make_plan($cr2, $vs->({ kind=>'view', name=>'Sedes', from=>'Tiendas Sur' }));
	like(join(' ',@{$pr2->{errors}}), qr/ya existen las dos vistas, 'Tiendas Sur' y 'Sedes'/, 'las dos existen: error');
	($cr2) = ctx($tr); $pr2 = make_plan($cr2, $vs->({ kind=>'view', name=>'Nada', from=>'Tampoco' }));
	like(join(' ',@{$pr2->{errors}}), qr/no existe ni 'Tampoco' ni 'Nada'/, 'ninguna existe: error');
	my (undef,$ev) = validate_state(vstate({ kind=>'view', name=>'Nueva', from=>'Sedes', create=>1, fields=>{ type=>'Sedes' } }));
	like(join(' ',@$ev), qr/"from" y "create" no van juntos/, 'from con create: error');
	($cr2) = ctx($tr); $pr2 = make_plan($cr2, $vs->({ kind=>'view', name=>'SEDES', from=>'Sedes' }));
	is(join(',', map { $_->{text} } @{$pr2->{actions}}), '"Sedes" -> "SEDES"', 'solo mayusculas: se renombra');

	# In the same state: the new name works; the old one, not
	my $t2 = Storable::dclone($tv);
	my ($c2) = ctx($t2); my $p2 = make_plan($c2, $vs->({ kind=>'view', name=>'Tiendas Sur', from=>'Tiendas' },
		{ kind=>'view', name=>'Sede Madrid', parent=>'Tiendas Sur' },
		{ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', views=>['Tiendas Sur'] }));
	is(scalar(@{$p2->{errors}}), 0, 'nombre nuevo en el mismo estado (padre y vista de una metrica): sin errores') or diag(join("\n",@{$p2->{errors}}));
	my $e2 = apply_plan($c2,$p2);
	is(scalar(@$e2), 0, '... aplicado') or diag(join("\n",@$e2));
	my %vw2 = map { $_->{name} => $_ } @{$t2->{views}};
	ok((grep { $_->[0]==162 && $_->[1]==$vw2{'Sede Madrid'}{id_cfg_view} } @{$t2->{v2v}}), '... Sede Madrid cuelga de la vista renombrada');
	ok((grep { $_->[0]==162 && $_->[1]==500 } @{$t2->{v2m}}), '... y la metrica esta en ella');
	($c2) = ctx(Storable::dclone($tv)); $p2 = make_plan($c2, $vs->({ kind=>'view', name=>'Tiendas Sur', from=>'Tiendas' },
		{ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', views=>['Tiendas'] }));
	like(join(' ',@{$p2->{errors}}), qr/la vista 'Tiendas' se renombra en este estado a 'Tiendas Sur': usar el nombre nuevo/, 'metrica con el nombre viejo: error');
	($c2) = ctx(Storable::dclone($tv)); $p2 = make_plan($c2, $vs->({ kind=>'view', name=>'Tiendas Sur', from=>'Tiendas' },
		{ kind=>'view', name=>'Sede Madrid', parent=>'Tiendas' }));
	like(join(' ',@{$p2->{errors}}), qr/la vista padre 'Tiendas' se renombra en este estado: usar su nombre nuevo/, 'padre con el nombre viejo: error');
	($c2) = ctx(Storable::dclone($tv)); $p2 = make_plan($c2, $vs->({ kind=>'view', name=>'Tiendas Sur', from=>'Tiendas' },
		{ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', views=>{ exact=>['Tiendas Sur'] } }));
	like(join(' ',@{$p2->{errors}}), qr/con la vista 'Tiendas Sur', que se renombra en este estado: en dos pasos/, 'views exact con la vista que se renombra: error');

	# Precondition: renamed in the console between plan and apply
	my $t3 = Storable::dclone($tv);
	my ($c3) = ctx($t3); my $p3 = make_plan($c3, $vs->({ kind=>'view', name=>'Tiendas Sur', from=>'Tiendas' }));
	my ($v3) = grep { $_->{id_cfg_view}==162 } @{$t3->{views}}; $v3->{name}='Otra cosa';
	like(join(' ',@{apply_plan($c3,$p3)}), qr/vista 'Tiendas': se llama 'Otra cosa'; ha cambiado desde el plan/, 'precondicion: renombrada en la consola entre plan y apply');
	is($v3->{name}, 'Otra cosa', '... y no se escribe nada');
}
# 0059: geodata "" or "-" empties it
{
	my $tg = base(); $tg->{devices}[0]{geodata}='40.4,-3.7';
	foreach my $g ('', '-') {
		my $t4 = Storable::dclone($tg);
		my ($b4,$e4) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', geodata=>$g }));
		is(scalar(@$e4), 0, "geodata '$g': valido");
		my ($c4) = ctx($t4); my $p4 = make_plan($c4,$b4);
		like(join(' ', map { $_->{text} } @{$p4->{actions}}), qr/geodata '40\.4,-3\.7' -> ''/, "geodata '$g': la vacia");
		is(scalar(@{apply_plan($c4,$p4)}), 0, '... aplicado');
		is($t4->{devices}[0]{geodata}, '', '... y queda vacia');
		my ($c5) = ctx($t4); is(scalar(@{make_plan($c5,$b4)->{actions}}), 0, '... el plan repetido, sin cambios');
	}
}

# Existing view with different fields: update (modify, phase 1)
my ($bkw) = validate_state(vstate({ kind=>'view', name=>'Sedes', fields=>{ type=>'General', itil_type=>3 } }));
my ($cw) = ctx($tv); my $plw = make_plan($cw,$bkw);
is(join(',', map { "$_->{kind}.$_->{op}" } @{$plw->{actions}}), 'view.update', 'vista existente con otro tipo: una modificacion (sin "create")');
like($plw->{actions}[0]{text}, qr/"Sedes" itil_type '1' -> '3', type 'Sedes' -> 'General'/, '... con el valor anterior y el nuevo');
like(CNMControl::Core::plan_text($plw), qr/MODIFICA: view\.itil_type en 1, view\.type en 1/, '... y contada por atributo');
is(scalar(@{$plw->{warnings}}), 0, '... sin avisos');
my $before_v = Storable::dclone($tv);
my ($sedes) = grep { $_->{name} eq 'Sedes' } @{$tv->{views}};
$sedes->{type}='Otro tipo';		# someone changes it in the console between plan and apply
my $ew = apply_plan($cw,$plw);
like(join(' ',@$ew), qr/vista 'Sedes': type vale 'Otro tipo' y el plan esperaba 'Sedes'; ha cambiado desde el plan/, 'precondicion: cambio entre plan y apply -> error');
($sedes) = grep { $_->{name} eq 'Sedes' } @{$tv->{views}};
is($sedes->{itil_type}, 1, '... y no se escribe nada (itil_type sigue en 1)');
$sedes->{type}='Sedes';
($cw) = ctx($tv); $plw = make_plan($cw,$bkw);
is(scalar(@{apply_plan($cw,$plw)}), 0, 'vista: modificacion aplicada');
($sedes) = grep { $_->{name} eq 'Sedes' } @{$tv->{views}};
is("$sedes->{type}/$sedes->{itil_type}", 'General/3', '... type e itil_type nuevos');
ok((grep { $_ eq 'metrics:170' } @{$tv->{cleared}}), '... y busquedas almacenadas limpiadas, como save()');
($cw) = ctx($tv); is(scalar(@{make_plan($cw,$bkw)->{actions}}), 0, '... el plan calculado otra vez sale vacio');

# Red cases: the plan is blocked and nothing is written
my @red = (
	[ 'ciclo con un enlace existente', {}, [ { kind=>'view', name=>'Sedes', parent=>'Tiendas' } ], qr/ciclo.*'Tiendas'/ ],
	[ 'ciclo entre dos vistas nuevas', {}, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'}, parent=>'B' },
														 { kind=>'view', name=>'B', create=>1, fields=>{type=>'Sedes'}, parent=>'A' } ], qr/ciclo/ ],
	[ 'padre inexistente', {}, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'}, parent=>'Nada' } ], qr/padre 'Nada' no existe/ ],
	[ 'padre a una vista que ya tiene dos', { two_parents=>1 }, [ { kind=>'view', name=>'Tiendas', parent=>'Plantilla' } ], qr/tiene 2 padres \('Sedes', 'Plantilla'\): una vista tiene un solo padre/ ],
	[ 'usuario inexistente', {}, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'}, users=>['nadie'] } ], qr/usuario 'nadie' no existe/ ],
	[ 'sin tipo', {}, [ { kind=>'view', name=>'A', create=>1 } ], qr/falta el tipo/ ],
	[ 'tipo inexistente', {}, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Otro'} } ], qr/tipo de vista 'Otro' no existe/ ],
	[ 'modelo con reglas', {}, [ { kind=>'view', name=>'A', create=>1, like=>'Con reglas' } ], qr/con reglas o con SLA/ ],
	[ 'modelo inexistente', {}, [ { kind=>'view', name=>'A', create=>1, like=>'Nada' } ], qr/modelo 'Nada' no existe/ ],
	[ 'IP local distinta', { ip=>'2.2.2.2' }, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'} } ], qr/\(2\.2\.2\.2\) no es el cid_ip.*\(1\.1\.1\.1\)/ ],
	[ 'sin IP local', { ip=>undef }, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'} } ], qr/no se puede saber la IP/ ],
	[ 'sin fila en cfg_cnms', { cnms=>[] }, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'} } ], qr/cfg_cnms no tiene/ ],
	[ 'cnm.cfg_cnms ilegible', { cnm_denied=>1 }, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'} } ], qr/no se puede leer cnm\.cfg_cnms/ ],
	[ 'dos cid_ip', { extra_view=>1 }, [ { kind=>'view', name=>'A', create=>1, fields=>{type=>'Sedes'} } ], qr/mas de un cid_ip/ ],
);
foreach my $c (@red) {
	my ($name,$over,$res,$re) = @$c;
	my $tr = vbase(); $tr->{$_}=$over->{$_} foreach (grep { $_ ne 'extra_view' && $_ ne 'two_parents' } keys %$over);
	push @{$tr->{views}}, { id_cfg_view=>180, name=>'Otra', type=>'Sedes', cid=>'default', cid_ip=>'3.3.3.3' } if ($over->{extra_view});
	push @{$tr->{v2v}}, [171,162,'default','1.1.1.1','default','1.1.1.1'] if ($over->{two_parents});
	my $before = Storable::dclone($tr);
	my ($bkr,$er0) = validate_state(vstate(@$res));
	my ($crr) = ctx($tr);
	my $plr = @$er0 ? { errors=>$er0, derived=>[], actions=>[] } : make_plan($crr,$bkr);
	like(join(' | ',@{$plr->{errors}}), $re, "rojo: $name");
	ok(CNMControl::Core::blocked($plr), "... bloquea el apply");
	is_deeply($tr, $before, "... y no ha escrito nada");
}
# Two views created with a wrong cid_ip: the second error is derived from the first
my $td = vbase(); $td->{ip}='2.2.2.2';
my ($bkd) = validate_state(vstate(map { { kind=>'view', name=>$_, create=>1, fields=>{type=>'Sedes'} } } ('A','B')));
my ($cd) = ctx($td); my $pld = make_plan($cd,$bkd);
is(scalar(@{$pld->{errors}}).'+'.scalar(@{$pld->{derived}}), '1+1', 'cid_ip: un error y el resto derivados');
# A metric to a view that cannot be created: derived
($bkd) = validate_state(vstate({ kind=>'view', name=>'A', create=>1 }, { kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', views=>['A'] }));
($cd) = ctx(vbase()); $pld = make_plan($cd,$bkd);
like(join(' ',@{$pld->{errors}}), qr/falta el tipo/, 'vista que no se puede crear: su error');
like(join(' ',@{$pld->{derived}}), qr/vista 'A' no existe ni se crea/, '... y el de la metrica, derivado');
# Two full definitions that disagree
my (undef,$erm) = validate_state(vstate({ kind=>'view', name=>'A', create=>1, like=>'Plantilla' }, { kind=>'view', name=>'a', create=>1, like=>'Sedes' }));
like(join(' ',@$erm), qr/repetido con valores distintos: 'like' distinto/, 'dos definiciones con distinto like: error');
my ($bkm) = validate_state(vstate({ kind=>'view', name=>'A', create=>1, like=>'Plantilla', users=>['noc'] }, { kind=>'view', name=>'A', create=>1, like=>'Plantilla', users=>['admin'] }));
is_deeply($bkm->{view}[0]{users}, ['noc','admin'], 'dos definiciones iguales salvo usuarios: se juntan (modo aditivo)');

# Failure in the middle of the view transaction: nothing stays
my $tf = vbase(); $tf->{fail_do}='INSERT IGNORE INTO cfg_user2view';
my ($cf) = ctx($tf);
my $before = Storable::dclone($tf);
my $ef = apply_plan($cf, make_plan($cf,$bkv));
like(join(' ',@$ef), qr/vistas \(deshecho\)/, 'error en la transaccion de vistas: se informa');
is_deeply([ map { $_->{name} } @{$tf->{views}} ], [ map { $_->{name} } @{$before->{views}} ], '... no queda ninguna vista nueva');
is_deeply($tf->{v2v}, $before->{v2v}, '... ni ningun enlace');
ok(!(grep { $_->{ip} eq '10.0.1.1' } @{$tf->{devices}}), '... y no se ha seguido con los dispositivos');

# Messages name the view as written, not as its key
my ($bkl) = validate_state(vstate({ kind=>'view', name=>'Sede Rara', create=>1 }));
my ($cl) = ctx(vbase()); my $pll = make_plan($cl,$bkl);
like($pll->{errors}[0], qr/\(view Sede Rara\): falta el tipo/, 'el mensaje nombra la vista como se escribio');

#=== 0010: defaults only when creating; differences of an existing device ==================
my $tc = base(); $tc->{devices}[0]{critic}=75; $tc->{devices}[0]{version}=2; $tc->{devices}[0]{community}='secreta';
my ($bkc) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100' },
											 { kind=>'device', name=>'nuevo-01', domain=>'local', ip=>'10.0.9.1' }));
my ($cc) = ctx($tc); my $plc = make_plan($cc,$bkc);
is(scalar(@{$plc->{warnings}}), 0, 'existente sin critic ni snmp en el estado: ni aviso ni cambio (no se aplica el 50 por defecto)');
like($plc->{actions}[0]{text}, qr/snmp=v0 \(\+ asistente\)$/, 'alta sin critic ni snmp: texto sin critic');
is(scalar(@{apply_plan($cc,$plc)}), 0, 'alta aplicada');
my ($nd) = grep { $_->{ip} eq '10.0.9.1' } @{$tc->{devices}};
is("$nd->{critic}/$nd->{version}/$nd->{community}", '50/0/', 'al crear: critic 50 y version 0 por defecto');
($bkc) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', critic=>100, snmp=>{ version=>2, community=>'otra' } }));
($cc) = ctx($tc); $plc = make_plan($cc,$bkc);
is(scalar(@{$plc->{warnings}}), 0, 'existente con community distinta: sin avisos (fase 2: se modifica)');
unlike(join(' ',@{$plc->{warnings}}, map { $_->{text} } @{$plc->{actions}}), qr/secreta|otra/, '... sin escribir ninguna comunidad');
is(join(' ', map { $_->{text} } @{$plc->{actions}}), "tda-00.local community (cambia; no se muestra), critic '75' -> '100' (+ MIB-2) (+ workset) (+ critic de sus alertas) (+ recarga de traps)", '... community y critic: una modificacion, con MIB-2 y workset');

#=== Modify, phase 1: device type, critic, geodata and user fields ============================
my $tm = base(); $tm->{devices}[0]{critic}=50; $tm->{devices}[0]{geodata}=''; $tm->{custom}{'10.0.0.100'}={ PROVEEDOR=>'Viejo' };
$tm->{types}=['Router','Switch'];
my ($bkm2) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', type=>'Switch', critic=>75,
												 geodata=>'40.4168,-3.7038', fields=>{ proveedor=>'Nuevo', 'CNM-METRICS'=>'x.json' } }));
my ($cm) = ctx($tm); my $plm = make_plan($cm,$bkm2);
is(join(',', map { "$_->{kind}.$_->{op}" } @{$plm->{actions}}), 'device.update', 'dispositivo existente con cambios: una modificacion');
like($plm->{actions}[0]{text}, qr/^tda-00\.local critic '50' -> '75', geodata '' -> '40\.4168,-3\.7038', type '' -> 'Switch', Proveedor 'Viejo' -> 'Nuevo', CNM-METRICS '-' -> 'x\.json' \(\+ critic de sus alertas\) \(\+ recarga de traps\)$/,
	'... cada cambio con su valor anterior (campo sin valor = -)');
like(CNMControl::Core::plan_text($plm), qr/MODIFICA: device\.CNM-METRICS en 1, device\.Proveedor en 1, device\.critic en 1, device\.geodata en 1, device\.type en 1/, '... contada por atributo');
my $tm_before = Storable::dclone($tm);
$tm->{custom}{'10.0.0.100'}{PROVEEDOR}='Tocado';		# changed in the console after the plan
my $em = apply_plan($cm,$plm);
like(join(' ',@$em), qr/dispositivos \(deshecho, no se ha modificado ninguno\): id_dev=12 \(10\.0\.0\.100\): Proveedor vale 'Tocado' y el plan esperaba 'Viejo'/,
	'precondicion de un campo de usuario: error');
is($tm->{devices}[0]{critic}, 50, '... y nada escrito (critic sigue en 50)');
ok(! $tm->{records}, '... ni ficha regenerada');
$tm->{custom}{'10.0.0.100'}{PROVEEDOR}='Viejo';
($cm) = ctx($tm); $plm = make_plan($cm,$bkm2);
is(scalar(@{apply_plan($cm,$plm)}), 0, 'modificacion aplicada');
is(join('/', @{$tm->{devices}[0]}{qw(type critic geodata)}), 'Switch/75/40.4168,-3.7038', '... devices: type, critic y geodata');
is_deeply($tm->{custom}{'10.0.0.100'}, { PROVEEDOR=>'Nuevo', 'CNM-METRICS'=>'x.json' }, '... campos de usuario');
is_deeply($tm->{records}, ['10.0.0.100:warning'], '... ficha regenerada por el motor, con el almacen en nivel warning (la comunidad no llega a engine.log)');
is($cm->{provision}->()->istore()->log_level(), 'info', '... y el nivel se restaura despues');
($cm) = ctx($tm); is(scalar(@{make_plan($cm,$bkm2)->{actions}}), 0, '... el plan calculado otra vez sale vacio');
# Precondition on a devices column
my $tp = base(); $tp->{devices}[0]{critic}=50;
my ($bkp) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', critic=>75 }));
my ($cp) = ctx($tp); my $plp = make_plan($cp,$bkp);
$tp->{devices}[0]{critic}=25;
like(join(' ',@{apply_plan($cp,$plp)}), qr/critic vale '25' y el plan esperaba '50'/, 'precondicion de una columna de devices: error');
is($tp->{devices}[0]{critic}, 25, '... y no se escribe');
# A device without a row in devices_custom_data: the other columns get '-'
my $tz = base();
my ($bkz) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', fields=>{ proveedor=>'ACME' } }));
my ($cz) = ctx($tz); is(scalar(@{apply_plan($cz, make_plan($cz,$bkz))}), 0, 'campo de usuario en un equipo sin fila de campos');
is_deeply($tz->{custom}{'10.0.0.100'}, { PROVEEDOR=>'ACME', 'CNM-METRICS'=>'-' }, "... la fila se crea y las demas columnas quedan en '-', como la consola");
# Undeclared attributes are not touched
my ($bkm3) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100' }));
($cm) = ctx($tm); is(scalar(@{make_plan($cm,$bkm3)->{actions}}), 0, 'sin atributos declarados: nada que modificar');
# Record failure: the data stays, warning
my $tr2 = base(); $tr2->{fail_record}=1;
my ($bkr2) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', critic=>100 }));
my ($cr2) = ctx($tr2); my $plr2 = make_plan($cr2,$bkr2);
is(scalar(@{apply_plan($cr2,$plr2)}), 0, 'fallo al regenerar la ficha: no es error');
is($tr2->{devices}[0]{critic}, 100, '... el dato queda escrito');
like(join(' ',@{$cr2->{apply_warnings}||[]}), qr/modificado, pero no se ha regenerado su ficha/, '... y se avisa');
# geodata validation
my (undef,$eg) = validate_state(vstate({ kind=>'device', name=>'a', domain=>'b', ip=>'1.1.1.1', geodata=>'x' x 31 }));
like(join(' ',@$eg), qr/geodata" de mas de 30/, 'geodata de mas de 30 caracteres: rechazado');

#=== 0010: validation errors derived from an earlier kind of the same line ================
my (undef,$e10,$d10) = validate_state(vstate(
	{ kind=>'device', name=>'MAL:1.2.3.4', domain=>'local', ip=>'10.0.9.2', _origin=>'e.csv linea 3' },
	map { { kind=>'metric', device=>'MAL:1.2.3.4.local', subtype=>$_, _origin=>'e.csv linea 3' } } ('disp_icmp','mon_icmp')));
is(scalar(@$e10).'+'.scalar(@$d10), '1+2', 'nombre no valido: 1 error y 2 derivados (las metricas de la misma linea)');
like($e10->[0], qr/solo letras, cifras, _ y -.*separador del CSV/, '... el error explica la regla y sugiere el separador');
my (undef,$e11,$d11) = validate_state(vstate(
	{ kind=>'metric', device=>'x', subtype=>'disp_icmp', _origin=>'e.csv linea 4' },
	{ kind=>'device', name=>'ok', domain=>'local', ip=>'300.1.1.1', _origin=>'e.csv linea 5' }));
is(scalar(@$e11).'+'.scalar(@$d11), '2+0', 'errores de lineas distintas: no son derivados');

#=== Modify, phase 2: status and SNMP, with the work of workset ===========================
my $t2 = base(); @{$t2->{devices}[0]}{qw(status version community critic)} = (0, 2, 'secreta', 50);
push @{$t2->{devices}}, { id_dev=>13, name=>'tda-01', domain=>'local', ip=>'10.0.0.101', type=>'', critic=>50, status=>0, version=>0 };
my ($bk2) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', status=>2, snmp=>{ version=>2, community=>'nueva' } },
										  { kind=>'device', name=>'tda-01', domain=>'local', ip=>'10.0.0.101', critic=>75 }));
my ($cw2) = ctx($t2); my $plw2 = make_plan($cw2,$bk2);
my %tx = map { $_->{ip} => $_->{text} } @{$plw2->{actions}};
is($tx{'10.0.0.100'}, "tda-00.local community (cambia; no se muestra), status '0' -> '2' (+ MIB-2) (+ workset) (+ recarga de traps)", 'status y community: modificacion con MIB-2 y workset');
is($tx{'10.0.0.101'}, "tda-01.local critic '50' -> '75' (+ critic de sus alertas) (+ recarga de traps)", 'solo critic: sin workset, con alertas y traps');
unlike(CNMControl::Core::plan_text($plw2), qr/secreta|nueva/, 'la comunidad no sale en el plan');
like(CNMControl::Core::plan_text($plw2), qr/MODIFICA: device\.community en 1, device\.critic en 1, device\.status en 1/, 'MODIFICA cuenta community sin su valor');
$t2->{devices}[0]{community}='tocada';		# changed after the plan
my $e2 = apply_plan($cw2,$plw2);
like(join(' ',@$e2), qr/id_dev=12 \(10\.0\.0\.100\): community ha cambiado desde el plan/, 'precondicion de la comunidad: error');
unlike(join(' ',@$e2), qr/tocada|secreta|nueva/, '... sin mostrar ningun valor');
ok(! $t2->{ws}, '... y sin regenerar nada');
$t2->{devices}[0]{community}='secreta';
($cw2) = ctx($t2); $plw2 = make_plan($cw2,$bk2);
is(scalar(@{apply_plan($cw2,$plw2)}), 0, 'status y SNMP: aplicado');
is(join('/', @{$t2->{devices}[0]}{qw(status version community)}), '2/2/nueva', '... devices: status, version y community');
is_deeply($t2->{ws}, [ 'subtables', 'work:12:default', 'consolidate' ], '... datos de los crawlers solo del dispositivo con status o SNMP, y una consolidacion');
($cw2) = ctx($t2); is(scalar(@{make_plan($cw2,$bk2)->{actions}}), 0, '... el plan calculado otra vez sale vacio');
# Regeneration fails: the data stays, and it is an error with the command to finish by hand
my $t3w = base(); $t3w->{fail_ws}=1;
my ($bk3w) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', status=>1 }));
my ($c3w) = ctx($t3w); my $e3w = apply_plan($c3w, make_plan($c3w,$bk3w));
like(join(' ',@$e3w), qr/no se han regenerado los datos de los crawlers \(store_crawler_work id_dev=12: simulated work failure\)\. Ejecutar: \/opt\/crawler\/bin\/workset -c default -i 12/,
	'fallo al regenerar: error con la orden para terminarlo a mano');
is($t3w->{devices}[0]{status}, 1, '... y el estado queda escrito');
#--- 0047: SNMPv3 (PROY-CNM-cnm-control-Diseno §3.13, V1 to V8) ------------------------
{
my $dv = sub { my ($ip,$sn)=@_; return { kind=>'device', name=>($ip eq '10.0.0.100' ? 'tda-00' : 'tda-01'), domain=>'local', ip=>$ip, snmp=>$sn }; };
my $v3base = sub { my $t=base(); $t->{v3} = { 7=>'perfil-a', 8=>'perfil-b', 9=>'doble', 10=>'Doble' };
	@{$t->{devices}[0]}{qw(version community status)} = (2, 'secreta', 0);
	push @{$t->{devices}}, { id_dev=>13, name=>'tda-01', domain=>'local', ip=>'10.0.0.101', type=>'', version=>3, community=>'7', status=>0 };
	return $t; };
# a) v2 -> v3, and v3 with the same profile: no change
my $t = $v3base->(); my ($c) = ctx($t);
my ($b) = validate_state(vstate($dv->('10.0.0.100', { version=>3, profile=>'perfil-a' }), $dv->('10.0.0.101', { version=>3, profile=>'PERFIL-A' })));
my $p = make_plan($c,$b);
is(scalar(@{$p->{errors}}), 0, 'v3: plan sin errores') or diag(join("\n",@{$p->{errors}}));
my %x = map { $_->{ip} => $_->{text} } @{$p->{actions}};
is($x{'10.0.0.100'}, "tda-00.local version '2' -> '3', perfil SNMPv3 (no tenia) -> 'perfil-a' (+ MIB-2) (+ workset)", 'v2 -> v3: el perfil por su nombre, sin la community');
ok(! exists $x{'10.0.0.101'}, 'v3 con el mismo perfil (sin distinguir mayusculas): sin cambios');
unlike(CNMControl::Core::plan_text($p), qr/secreta|CLAVE/, 'ni la community ni las claves del perfil en el plan');
my $ea = apply_plan($c,$p);
is(scalar(@$ea), 0, 'v2 -> v3: aplicado') or diag(join("\n",@$ea));
unlike(join(' ',@$ea, @{$c->{apply_warnings}||[]}), qr/CLAVE|secreta/, '... ni en los errores ni en los avisos');
is(join('/', @{$t->{devices}[0]}{qw(version community)}), '3/7', '... devices: version 3 y el id del perfil en community, como el motor');
is(join(',', @{$t->{mib2_asked}||[]}), '10.0.0.100:v3:u-perfil-a:clave', '... MIB-2 preguntada con los datos del perfil');
is($t->{devices}[0]{sysdesc}, 'Linux v3', '... y escrita');
($c) = ctx($t); is(scalar(@{make_plan($c,$b)->{actions}}), 0, '... el plan repetido, sin cambios');
# b) change of profile, v3 -> v2 and v3 -> 0
$t = $v3base->(); ($c) = ctx($t);
($b) = validate_state(vstate($dv->('10.0.0.101', { version=>3, profile=>'perfil-b' })));
$p = make_plan($c,$b);
like(join(' ', map { $_->{text} } @{$p->{actions}}), qr/perfil SNMPv3 'perfil-a' -> 'perfil-b' \(\+ MIB-2\)/, 'cambio de perfil: los dos nombres');
unlike(join(' ', map { $_->{text} } @{$p->{actions}}), qr/community/, '... sin hablar de community');
($b) = validate_state(vstate($dv->('10.0.0.101', { version=>2, community=>'nueva2' })));
($c) = ctx($t); $p = make_plan($c,$b);
like(join(' ', map { $_->{text} } @{$p->{actions}}), qr/version '3' -> '2', perfil SNMPv3 'perfil-a' -> \(sin perfil: community\)/, 'v3 -> v2: el perfil que se quita, y la community sin mostrar');
unlike(CNMControl::Core::plan_text($p), qr/nueva2/, '... la community nueva no sale');
($b) = validate_state(vstate($dv->('10.0.0.101', { version=>0 })));
($c) = ctx($t); $p = make_plan($c,$b);
like(join(' ', map { $_->{text} } @{$p->{actions}}), qr/version '3' -> '0', perfil SNMPv3 'perfil-a' -> \(sin SNMP\)/, 'v3 -> 0: el perfil que se quita');
# c) errors: a profile that does not exist, a repeated name (V8)
foreach my $k ([ 'no-existe', qr/el perfil SNMPv3 'no-existe' no existe \(se crea en la consola\)/ ], [ 'doble', qr/2 perfiles SNMPv3 se llaman 'doble': no se sabe cual/ ]) {
	($b) = validate_state(vstate($dv->('10.0.0.100', { version=>3, profile=>$k->[0] })));
	($c) = ctx($v3base->()); $p = make_plan($c,$b);
	like(join(' ',@{$p->{errors}}), $k->[1], "v3: $k->[0]"); is(scalar(@{$p->{actions}}), 0, '... sin acciones'); }
# d) a new device with v3: the id of the profile in the community column of the engine file
$t = $v3base->(); ($c) = ctx($t);
($b) = validate_state(vstate({ kind=>'device', name=>'nuevo-v3', domain=>'local', ip=>'10.0.0.160', snmp=>{ version=>3, profile=>'perfil-b' } }));
$p = make_plan($c,$b);
like(join(' ', map { $_->{text} } @{$p->{actions}}), qr/nuevo-v3\.local 10\.0\.0\.160 snmp=v3 perfil 'perfil-b'/, 'alta v3: con el nombre del perfil');
is(scalar(@{apply_plan($c,$p)}), 0, 'alta v3: aplicada');
my ($nd) = grep { $_->{ip} eq '10.0.0.160' } @{$t->{devices}};
is(join('/', @$nd{qw(version community)}), '3/8', '... version 3 y el id del perfil, como lo guarda el motor');
# e) an empty version is 0 (V5)
$t = base(); $t->{devices}[0]{version}=''; ($c) = ctx($t);
($b) = validate_state(vstate($dv->('10.0.0.100', { version=>0 })));
is(scalar(@{make_plan($c,$b)->{actions}}), 0, 'version vacia y se declara 0: sin cambios, como para el motor');
}
# Empty SNMP from a profile declares nothing; a community without a version is an error
my ($bk5) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', snmp=>{} }));
ok(! exists $bk5->{device}[0]{snmp}, 'snmp {} (celdas vacias): no declara nada');
my (undef,$e5) = validate_state(vstate({ kind=>'device', name=>'a', domain=>'b', ip=>'1.1.1.1', snmp=>{ community=>'x' } }));
like(join(' ',@$e5), qr/snmp\.version obligatoria/, 'community sin version: error (no se supone version 0)');
# Status when creating
my $t6 = base();
my ($bk6) = validate_state(vstate({ kind=>'device', name=>'nuevo-02', domain=>'local', ip=>'10.0.9.3', status=>2 }));
my ($c6) = ctx($t6); my $pl6 = make_plan($c6,$bk6);
like($pl6->{actions}[0]{text}, qr/status=2/, 'alta con status: en el plan');
is(scalar(@{apply_plan($c6,$pl6)}), 0, '... aplicada');
my ($n6) = grep { $_->{ip} eq '10.0.9.3' } @{$t6->{devices}};
is($n6->{status}, 2, '... con el status en el CSV del motor');

#=== MIB-2 when SNMP changes (0013) ==========================================================
my $tmb = base(); @{$tmb->{devices}[0]}{qw(version community sysdesc mac)} = (2, 'vieja', 'antes', '00:00:00:00:00:00');
push @{$tmb->{devices}}, { id_dev=>13, name=>'tda-01', domain=>'local', ip=>'10.0.0.101', type=>'', version=>2, community=>'vieja', sysdesc=>'antes', status=>0 },
								 { id_dev=>14, name=>'tda-02', domain=>'local', ip=>'10.0.0.102', type=>'', version=>2, community=>'vieja', sysdesc=>'antes', status=>0 },
								 { id_dev=>15, name=>'tda-03', domain=>'local', ip=>'10.0.0.103', type=>'', version=>2, community=>'vieja', sysdesc=>'antes', status=>0 };
my ($bkmb) = validate_state(vstate(
	{ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', snmp=>{ version=>2, community=>'buena' } },
	{ kind=>'device', name=>'tda-01', domain=>'local', ip=>'10.0.0.101', snmp=>{ version=>2, community=>'mala' } },
	{ kind=>'device', name=>'tda-02', domain=>'local', ip=>'10.0.0.102', snmp=>{ version=>0 } },
	{ kind=>'device', name=>'tda-03', domain=>'local', ip=>'10.0.0.103', status=>2 }));
my ($cmb) = ctx($tmb); my $plmb = make_plan($cmb,$bkmb);
my %mt = map { $_->{ip} => $_->{text} } @{$plmb->{actions}};
like($mt{'10.0.0.103'}, qr/status '0' -> '2' \(\+ workset\) \(\+ recarga de traps\)$/, 'solo status: sin MIB-2');
is(scalar(@{apply_plan($cmb,$plmb)}), 0, 'SNMP cambiado en tres equipos: aplicado');
is_deeply([ sort @{$tmb->{mib2_asked}} ], [ '10.0.0.100:v2:ok', '10.0.0.101:v2:otra' ], 'MIB-2 preguntada con la comunidad nueva, solo a los equipos con version 1 o 2');
my %dv = map { $_->{ip} => $_ } @{$tmb->{devices}};
is(join('|', @{$dv{'10.0.0.100'}}{qw(sysdesc sysoid sysloc enterprise mac mac_vendor network switch)}), 'Linux x86|.1.3.6.1.4.1.8072|CPD|8072|aa:bb:cc:dd:ee:ff|ACME|10.0.0.0|0',
	'responde: columnas de store_device (sysdesc sin saltos, mac a 17)');
is(join('|', @{$dv{'10.0.0.101'}}{qw(sysdesc sysoid sysloc enterprise)}), '** sin respuesta snmp **|** sin respuesta snmp **|** sin respuesta snmp **|0', 'no responde: los valores del motor');
like(join(' ',@{$cmb->{apply_warnings}}), qr/device 10\.0\.0\.101: no responde por SNMP con los datos nuevos \(Timeout\)/, '... y aviso');
unlike(join(' ',@{$cmb->{apply_warnings}}), qr/10\.0\.0\.10[02]/, 'sin aviso para el que responde ni para version 0');
is($dv{'10.0.0.102'}{sysdesc}, '** sin respuesta snmp **', 'version 0: sin preguntar, los valores del motor');
is($dv{'10.0.0.103'}{sysdesc}, 'antes', 'solo status: MIB-2 sin tocar');
# A part of the MIB that does not answer in time: warning; a plain 'OK': none
push @{$tmb->{devices}}, { id_dev=>16, name=>'tda-04', domain=>'local', ip=>'10.0.0.104', type=>'', version=>2, community=>'vieja', status=>0 };
($bkmb) = validate_state(vstate({ kind=>'device', name=>'tda-04', domain=>'local', ip=>'10.0.0.104', snmp=>{ version=>2, community=>'buena' } }));
($cmb) = ctx($tmb); is(scalar(@{apply_plan($cmb, make_plan($cmb,$bkmb))}), 0, 'MIB-2 con una parte sin respuesta: aplicado');
like(join(' ',@{$cmb->{apply_warnings}||[]}), qr/device 10\.0\.0\.104: MIB-2 incompleta: OKTimeout en partes de la MIB/, '... y aviso de MIB-2 incompleta');

#=== One parent: move, two parents, precondition (0015) ======================================
my $tmv = vbase();		# Sedes(170) > Tiendas(162); Plantilla(171) without parent
my ($bkmv) = validate_state(vstate({ kind=>'view', name=>'Tiendas', parent=>'Plantilla' }));
my ($cmv) = ctx($tmv); my $plmv = make_plan($cmv,$bkmv);
is(join(' ', map { "$_->{op}: $_->{text}" } @{$plmv->{actions}}), 'move: "Tiendas" padre "Sedes" -> "Plantilla"', 'otro padre: se mueve la vista');
is(scalar(@{apply_plan($cmv,$plmv)}), 0, '... aplicado');
is_deeply([ map { "$_->[0]>$_->[1]" } @{$tmv->{v2v}} ], [ '171>162' ], '... el enlace viejo se borra y queda uno');
my %vmv = map { $_->{name} => $_ } @{$tmv->{views}};
is("$vmv{Sedes}{nsubviews}/$vmv{Plantilla}{nsubviews}", '0/1', '... y los contadores de los dos padres');
($cmv) = ctx($tmv); is(scalar(@{make_plan($cmv,$bkmv)->{actions}}), 0, '... el plan calculado otra vez sale vacio');
# A move replaces the old link also for the cycle check: Sedes > Tiendas becomes
# Plantilla > Tiendas > Sedes, which is not a cycle
my ($bkcy) = validate_state(vstate({ kind=>'view', name=>'Tiendas', parent=>'Plantilla' }, { kind=>'view', name=>'Sedes', parent=>'Tiendas' }));
my ($ccy) = ctx(vbase()); my $plcy = make_plan($ccy,$bkcy);
is(scalar(@{$plcy->{errors}}), 0, 'mover e invertir padre e hija en el mismo estado: no es un ciclo') or diag(join(' ',@{$plcy->{errors}}));
is(join(',', sort map { $_->{op} } @{$plcy->{actions}}), 'move,parent+', '... mover Tiendas y dar padre a Sedes');
# Same parent: nothing
($bkmv) = validate_state(vstate({ kind=>'view', name=>'Tiendas', parent=>'plantilla' }));
($cmv) = ctx($tmv); is(scalar(@{make_plan($cmv,$bkmv)->{actions}}), 0, 'mismo padre (sin distinguir mayusculas): nada');
# Precondition: the parents change between plan and apply
($bkmv) = validate_state(vstate({ kind=>'view', name=>'Tiendas', parent=>'Sedes' }));
($cmv) = ctx($tmv); $plmv = make_plan($cmv,$bkmv);
push @{$tmv->{v2v}}, [170,162,'default','1.1.1.1','default','1.1.1.1'];		# someone links it in the console
like(join(' ',@{apply_plan($cmv,$plmv)}), qr/vista 'Tiendas': sus padres han cambiado desde el plan/, 'precondicion de los padres: error');
is(scalar(grep { $_->[1]==162 } @{$tmv->{v2v}}), 2, '... y no se toca nada');
# A view with two parents: warning without "parent"; error with it (red cases above)
my ($bk2p) = validate_state(vstate({ kind=>'view', name=>'Tiendas', users=>['noc'] }));
my ($c2p) = ctx($tmv); my $pl2p = make_plan($c2p,$bk2p);
like(join(' ',@{$pl2p->{warnings}}), qr/tiene 2 padres \('Sedes', 'Plantilla'\)/, 'vista con dos padres sin "parent": aviso');
is(scalar(@{$pl2p->{errors}}), 0, '... sin error');
# "parents" is not accepted any more; "parent" must agree in two definitions
my (undef,$ep) = validate_state(vstate({ kind=>'view', name=>'A', parents=>['B'] }));
like(join(' ',@$ep), qr/"parents" ya no se admite: una vista tiene un solo padre; usar "parent"/, '"parents": error que explica el cambio');
my (undef,$ep2) = validate_state(vstate({ kind=>'view', name=>'A', parent=>'B' }, { kind=>'view', name=>'A', parent=>'C' }));
like(join(' ',@$ep2), qr/'parent' distinto en las dos definiciones/, 'dos definiciones con distinto padre: error');


#=== 0016: the default domain only when creating ==============================================
my $tdd = base(); $tdd->{devices}[0]{domain}='es.local'; $tdd->{devices}[0]{critic}=50;
my @rdd = ({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', critic=>75, _domain_default=>1, _origin=>'d.csv linea 2' },
			  { kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', c_label=>'nuevo', _origin=>'d.csv linea 2' });
my ($bkdd,$edd) = validate_state(vstate(@rdd));
is(scalar(@$edd), 0, '_domain_default: admitido por la validacion');
my ($cdd) = ctx($tdd); my $pldd = make_plan($cdd,$bkdd);
is(scalar(@{$pldd->{errors}}).'+'.scalar(@{$pldd->{derived}}), '0+0', 'IP y nombre existentes en otro dominio, dominio por defecto: sin errores')
	or diag(join(' ',@{$pldd->{errors}},@{$pldd->{derived}}));
is(join(' | ', map { $_->{text} } @{$pldd->{actions}}), "tda-00.es.local critic '50' -> '75' (+ critic de sus alertas) (+ recarga de traps) | tda-00.es.local disp_icmp: \"viejo\" -> \"nuevo\"",
	'... se modifica el equipo con su dominio, y la metrica lo encuentra');
is(scalar(@{apply_plan($cdd,$pldd)}), 0, '... aplicado');
is("$tdd->{devices}[0]{critic}/$tdd->{devices}[0]{domain}/$tdd->{metrics}[0]{c_label}", '75/es.local/nuevo', '... critic y c_label escritos; el dominio no cambia');
# Without the mark (domain written in the CSV): conflict, as before
delete $rdd[0]{_domain_default};
my ($bkd2) = validate_state(vstate(@rdd)); my ($cd2) = ctx(base()); $cd2->{dbh}{t}{devices}[0]{domain}='es.local';
like(join(' ',@{make_plan($cd2,$bkd2)->{errors}}), qr/la IP ya es de tda-00\.es\.local/, 'dominio escrito en el CSV y distinto: conflicto, como antes');
# A different name with the default domain: still a conflict
my ($bkd3) = validate_state(vstate({ kind=>'device', name=>'otro', domain=>'local', ip=>'10.0.0.100', _domain_default=>1 }));
my ($cd3) = ctx(base());
like(join(' ',@{make_plan($cd3,$bkd3)->{errors}}), qr/la IP ya es de tda-00\.local/, 'nombre distinto con dominio por defecto: conflicto');

#=== 0018: critic of the alerts and reload of trap_manager, as the device screen =============
my $RF = "$CNMControl::Kind::Device::TMP_WEB/syslog.reload";
sub reload_text { return (-e $RF) ? do { open(my $h,'<',$RF); local $/; <$h> } : undef; }
my $ta = base(); @{$ta->{devices}[0]}{qw(critic status)} = (50, 0);
push @{$ta->{devices}}, { id_dev=>13, name=>'tda-01', domain=>'local', ip=>'10.0.0.101', type=>'', critic=>50, status=>0, geodata=>'' };
unlink $RF;
my ($bka) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', critic=>75 }));
my ($ca) = ctx($ta); my $pla = make_plan($ca,$bka);
is(scalar(@{apply_plan($ca,$pla)}), 0, 'critic: aplicado');
is_deeply($ta->{alert_critic}, { 'alerts:12'=>75, 'alerts_read:12'=>75 }, '... el critic nuevo en alerts y alerts_read, solo de ese equipo');
is(reload_text(), '1', "... y se pide la recarga del gestor de traps ('1' en syslog.reload)");
# status only: reload, no alerts; written after another '1' (append, as the console)
my ($bks) = validate_state(vstate({ kind=>'device', name=>'tda-01', domain=>'local', ip=>'10.0.0.101', status=>2 }));
delete $ta->{alert_critic};
my ($cs) = ctx($ta); my $pls = make_plan($cs,$bks);
is(scalar(@{apply_plan($cs,$pls)}), 0, 'status: aplicado');
ok(! $ta->{alert_critic}, '... sin tocar las alertas');
is(reload_text(), '11', '... recarga pedida otra vez, anadiendo al fichero');
# Other attributes: neither
unlink $RF;
my ($bko) = validate_state(vstate({ kind=>'device', name=>'tda-01', domain=>'local', ip=>'10.0.0.101', geodata=>'1,2', fields=>{ proveedor=>'X' } }));
my ($co) = ctx($ta); my $plo = make_plan($co,$bko);
unlike($plo->{actions}[0]{text}, qr/alertas|traps/, 'geodata y campo de usuario: el plan no anuncia ni alertas ni traps');
is(scalar(@{apply_plan($co,$plo)}), 0, '... aplicado');
ok((! $ta->{alert_critic}) && (! -e $RF), '... sin tocar alertas ni pedir recarga');
# The alerts go in the transaction: if they fail, nothing is written and no reload is asked
my $tf = base(); $tf->{devices}[0]{critic}=50; $tf->{fail_do}='^UPDATE alerts_read';
my ($cf) = ctx($tf); my $plf = make_plan($cf,$bka);
like(join(' ',@{apply_plan($cf,$plf)}), qr/deshecho, no se ha modificado ninguno.*simulated failure/, 'fallo en alerts_read: error');
is($tf->{devices}[0]{critic}, 50, '... devices.critic sin cambiar');
ok((! $tf->{alert_critic}) && (! -e $RF), '... ni alertas ni recarga');
# The reload file cannot be written: error with the command; the data stays
my $tw = base(); $tw->{devices}[0]{critic}=50;
{	local $CNMControl::Kind::Device::RELOAD = 'no/existe/syslog.reload';
	my ($cw) = ctx($tw); my $ew = apply_plan($cw, make_plan($cw,$bka));
	like(join(' ',@$ew), qr/no se ha pedido la recarga del gestor de traps .*Ejecutar: echo 1 >> \S+no\/existe\/syslog\.reload/, 'recarga imposible: error con la orden');
	is($tw->{devices}[0]{critic}, 75, '... y el dato queda escrito');
}
unlink $RF;

#=== 0019: phase 3, name, domain or IP of a device ==========================================
sub ibase {
	my $t = base(); $RF = "$CNMControl::Kind::Device::TMP_WEB/syslog.reload"; unlink $RF;
	@{$t->{devices}[0]}{qw(critic status version geodata)} = (50, 0, 0, '');
	$t->{metrics}[0]{label} = 'Disponibilidad (tda-00.local)'; $t->{metrics}[0]{c_label} = 'Disp tda-00 y 10.0.0.100';
	$t->{tm2iid} = [ { id_dev=>12, label=>'Disponibilidad (tda-00.local)' }, { id_dev=>12, label=>'Otra (tda-00.local) fin' } ];
	$t->{remote} = [ [ 7, '10.0.0.100' ], [ 8, '10.9.9.9' ] ];
	$t->{tasks}  = [ { name=>'t1', ip=>'10.0.0.100' }, { name=>'t2', ip=>'10.9.9.9' } ];
	$t->{responds} = { '10.0.0.100'=>1, '10.0.0.150'=>1 };
	return $t;
}
# Rename
my $ti = ibase();
my ($bki,$ei) = validate_state(vstate({ kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' } },
	{ kind=>'metric', device=>'tda-10.local', subtype=>'mon_icmp' }));
is(scalar(@$ei), 0, 'renombrar: estado valido');
my ($ci) = ctx($ti); my $pli = make_plan($ci,$bki);
is(scalar(@{$pli->{errors}}), 0, '... plan sin errores') or diag(join("\n",@{$pli->{errors}}));
is(join(' | ', map { "$_->{op}: $_->{text}" } @{$pli->{actions}}),
	'rename: tda-00.local -> tda-10.local (+ etiquetas de sus metricas) (+ asistente) (+ recarga de traps) | provision: tda-10.local mon_icmp (lapse 300)',
	'... una accion rename y la metrica del nombre nuevo encuentra el equipo');
like(join(' ',@{$pli->{warnings}}), qr/1 metricas con 'tda-00' en el titulo, que no se cambia: disp_icmp "Disp tda-00 y 10\.0\.0\.100"\. Para cambiarlo: columna c_label/,
	'... aviso de los titulos con el nombre anterior');
like(CNMControl::Core::plan_text($pli), qr/MODIFICA: device\.name en 1/, '... MODIFICA cuenta el nombre');
is(scalar(@{apply_plan($ci,$pli)}), 0, '... aplicado') or diag(join("\n",@{apply_plan($ci,$pli)}));
is("$ti->{devices}[0]{name}.$ti->{devices}[0]{domain} $ti->{devices}[0]{ip}", 'tda-10.local 10.0.0.100', '... devices: el nombre nuevo, la misma IP');
is($ti->{metrics}[0]{label}, 'Disponibilidad (tda-10.local)', '... el sufijo de la etiqueta de la metrica');
is(join(' | ', map { $_->{label} } @{$ti->{tm2iid}}), 'Disponibilidad (tda-10.local) | Otra (tda-00.local) fin', '... y el de la plantilla, solo al final');
is($ti->{metrics}[0]{c_label}, 'Disp tda-00 y 10.0.0.100', '... el titulo no se toca');
is_deeply($ti->{asst}, [ 'vectors', 'reset', 'app:12:10.0.0.100:tda-10' ], '... asistente recalculado despues del cambio, con el nombre nuevo');
ok(! $ti->{ws}, '... sin workset (renombrar no lo pide, como la consola)');
is(reload_text(), '1', '... recarga del gestor de traps');
is_deeply($ti->{records}, [ '10.0.0.100:warning' ], '... ficha regenerada');
is(join(',', map { $_->{name} } grep { $_->{id_dev}==12 } @{$ti->{metrics}}), 'disp_icmp,mon_icmp', '... la metrica del estado, provisionada en el mismo equipo');
($ci) = ctx($ti); my $pli2 = make_plan($ci,$bki);
is(scalar(@{$pli2->{actions}}).'/'.scalar(@{$pli2->{errors}}).'/'.scalar(@{$pli2->{warnings}}), '0/0/0', '... el plan calculado otra vez sale vacio, sin errores ni avisos');
# IP change, with a metric that uses the new IP
my $tp3 = ibase();
my ($bkp3) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.150', from=>{ ip=>'10.0.0.100' } },
	{ kind=>'metric', device=>'10.0.0.150', subtype=>'disp_icmp', c_label=>'Disp nueva' }));
my ($cp3) = ctx($tp3); my $plp3 = make_plan($cp3,$bkp3);
is(scalar(@{$plp3->{errors}}), 0, 'cambio de IP: plan sin errores') or diag(join("\n",@{$plp3->{errors}}));
is($plp3->{actions}[0]{op}.': '.$plp3->{actions}[0]{text},
	"ip: tda-00.local ip '10.0.0.100' -> '10.0.0.150' (+ alertas remotas y tareas) (+ MIB-2) (+ workset) (+ asistente) (+ recarga de traps)", '... una accion ip, con todo lo que hace la consola');
like(join(' ',@{$plp3->{warnings}}), qr/1 metricas con '10\.0\.0\.100' en el titulo/, '... aviso de los titulos con la IP anterior');
like(CNMControl::Core::plan_text($plp3), qr/MODIFICA: device\.ip en 1, metric\.c_label en 1/, '... MODIFICA cuenta la IP y el titulo que cambia');
is(scalar(@{apply_plan($cp3,$plp3)}), 0, '... aplicado');
is($tp3->{devices}[0]{ip}, '10.0.0.150', '... devices: la IP nueva');
is(join(' ', map { "$_->[0]:$_->[1]" } @{$tp3->{remote}}), '7:10.0.0.150 8:10.9.9.9', '... alertas remotas de la IP anterior, a la nueva');
is(join(' ', map { "$_->{name}:$_->{ip}" } @{$tp3->{tasks}}), 't1:10.0.0.150 t2:10.9.9.9', '... y tareas');
is_deeply($tp3->{ws}, [ 'subtables', 'work:12:default', 'consolidate' ], '... workset');
is($tp3->{devices}[0]{sysdesc}, '** sin respuesta snmp **', '... MIB-2 escrita (sin SNMP: lo que deja el motor)');
is_deeply($tp3->{asst}, [ 'vectors', 'reset', 'app:12:10.0.0.150:tda-00' ], '... asistente con la IP nueva');
is_deeply($tp3->{records}, [ '10.0.0.150:warning' ], '... ficha de la IP nueva');
is($tp3->{metrics}[0]{c_label}, 'Disp nueva', '... la metrica de la IP nueva encuentra el equipo');
is($tp3->{metrics}[0]{label}, 'Disponibilidad (tda-00.local)', '... la etiqueta no cambia (no cambia el nombre)');
($cp3) = ctx($tp3); my $plp3b = make_plan($cp3,$bkp3);
is(scalar(@{$plp3b->{actions}}).'/'.scalar(@{$plp3b->{errors}}), '0/0', '... el plan calculado otra vez sale vacio y sin errores (ya hecho)');
# A metric with the old IP or the old name: error
my ($bkg) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.150', from=>{ ip=>'10.0.0.100' } },
	{ kind=>'metric', device=>'10.0.0.100', subtype=>'disp_icmp', c_label=>'x' }));
my ($cg) = ctx(ibase());
like(join(' ',@{make_plan($cg,$bkg)->{errors}}), qr/el dispositivo '10\.0\.0\.100' pasa a ser '10\.0\.0\.150' en este estado/, 'metrica con la IP anterior: error');
($bkg) = validate_state(vstate({ kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' } },
	{ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', c_label=>'x' }));
($cg) = ctx(ibase());
like(join(' ',@{make_plan($cg,$bkg)->{errors}}), qr/el dispositivo 'tda-00\.local' pasa a ser 'tda-10\.local'/, 'metrica con el nombre anterior: error');
# Conflicts
sub iplan { my ($t,@r)=@_; my ($bk,$e) = validate_state(vstate(@r)); return { errors=>$e } if (@$e); my ($c) = ctx($t); return make_plan($c,$bk); }
my $tx2 = ibase(); push @{$tx2->{devices}}, { id_dev=>13, name=>'tda-10', domain=>'local', ip=>'10.0.0.150', type=>'' };
like(join(' ',@{iplan($tx2, { kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.150', from=>{ ip=>'10.0.0.100' } })->{errors}}),
	qr/la IP nueva 10\.0\.0\.150 ya es de tda-10\.local \(id_dev=13\)/, 'IP nueva ocupada: error');
like(join(' ',@{iplan($tx2, { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' } })->{errors}}),
	qr/el nombre nuevo tda-10\.local ya lo usa la IP 10\.0\.0\.150 \(id_dev=13\)/, 'nombre nuevo ocupado: error');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'otro' } })->{errors}}),
	qr/la IP 10\.0\.0\.100 es de tda-00\.local \(id_dev=12\), no de otro\.local/, 'nombre anterior que no es el del equipo: error');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.150', from=>{ ip=>'10.0.0.99' } })->{errors}}),
	qr/no hay ningun dispositivo con la IP 10\.0\.0\.99 \(ni con la nueva, 10\.0\.0\.150\)/, 'IP anterior sin equipo: error');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'otro', domain=>'local', ip=>'10.0.0.150', from=>{ ip=>'10.0.0.100' } })->{errors}}),
	qr/la IP 10\.0\.0\.100 es de tda-00\.local \(id_dev=12\), no de otro\.local/, 'cambio de IP con otro nombre: error');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.99', from=>{ name=>'tda-00' } })->{errors}}),
	qr/no hay ningun dispositivo con la IP 10\.0\.0\.99: nada que renombrar/, 'renombrar sin equipo en esa IP: error');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' }, _origin=>'a linea 2' },
										{ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.150', from=>{ ip=>'10.0.0.100' }, _origin=>'a linea 3' })->{errors}}),
	qr/ya esta en a linea 2: un dispositivo, un recurso/, 'el mismo equipo en dos recursos: error');
my $tx3 = ibase(); push @{$tx3->{devices}}, { id_dev=>13, name=>'tda-01', domain=>'local', ip=>'10.0.0.101', type=>'' };
like(join(' ',@{iplan($tx3, { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' } },
								  { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.101', from=>{ name=>'tda-01' } })->{errors}}),
	qr/el nombre nuevo tda-10\.local lo usa otro dispositivo de este estado/, 'dos equipos al mismo nombre nuevo: error');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' } },
										{ kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.9.9' })->{errors}}),
	qr/el nombre o la IP los toma otro dispositivo de este estado/, 'alta con el nombre que toma un renombrado: error');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.9.9' },
										{ kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' } })->{errors}}),
	qr/el nombre nuevo tda-10\.local lo usa otro dispositivo de este estado/, '... y en el otro orden');
like(join(' ',@{iplan(ibase(), { kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100' })->{errors}}),
	qr/la IP ya es de tda-00\.local \(id_dev=12\) \(para cambiarle el nombre: columna name_from\)/, 'sin from y nombre distinto: conflicto, con la pista');
# Precondition: someone changed it after the plan
my $tq = ibase(); my ($bkq) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.150', from=>{ ip=>'10.0.0.100' } }));
my ($cq) = ctx($tq); my $plq = make_plan($cq,$bkq);
push @{$tq->{devices}}, { id_dev=>13, name=>'otro', domain=>'local', ip=>'10.0.0.150', type=>'' };
like(join(' ',@{apply_plan($cq,$plq)}), qr/deshecho, no se ha modificado ninguno\): id_dev=12 \(10\.0\.0\.100\): la IP nueva 10\.0\.0\.150 ya la tiene otro dispositivo/, 'IP nueva ocupada despues del plan: error');
is(join(' ', $tq->{devices}[0]{ip}, map { $_->[1] } @{$tq->{remote}}), '10.0.0.100 10.0.0.100 10.9.9.9', '... nada escrito');
ok((! $tq->{asst}) && (! -e $RF), '... ni asistente ni recarga');
my $tq2 = ibase(); my ($bkq2) = validate_state(vstate({ kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' } }));
my ($cq2) = ctx($tq2); my $plq2 = make_plan($cq2,$bkq2);
$tq2->{devices}[0]{name}='cambiado';
like(join(' ',@{apply_plan($cq2,$plq2)}), qr/name vale 'cambiado' y el plan esperaba 'tda-00'/, 'nombre cambiado despues del plan: error');
is($tq2->{metrics}[0]{label}, 'Disponibilidad (tda-00.local)', '... la etiqueta sin tocar');
my $tq3 = ibase(); my ($cq3) = ctx($tq3); my $plq3 = make_plan($cq3,$bkq2);
push @{$tq3->{devices}}, { id_dev=>13, name=>'tda-10', domain=>'local', ip=>'10.0.0.101', type=>'' };
like(join(' ',@{apply_plan($cq3,$plq3)}), qr/el nombre nuevo tda-10\.local ya lo tiene otro dispositivo; ha cambiado desde el plan/, 'nombre nuevo ocupado despues del plan: error');
is($tq3->{devices}[0]{name}, 'tda-00', '... nada escrito');
# The assistant fails: error with the command, the data stays; empty assistant: warning
my $ta3 = ibase(); $ta3->{fail_assist}=1; my ($ca3) = ctx($ta3);
like(join(' ',@{apply_plan($ca3, make_plan($ca3,$bkq))}), qr/no se ha recalculado su asistente \(simulated assistant failure\)\. Ejecutar: \/opt\/crawler\/bin\/prov_device_app_metrics -c default -i 12/,
	'fallo del asistente: error con la orden');
is($ta3->{devices}[0]{ip}, '10.0.0.150', '... y el cambio queda escrito');
my $ta4 = ibase(); $ta4->{responds}={}; my ($ca4) = ctx($ta4);
is(scalar(@{apply_plan($ca4, make_plan($ca4,$bkq))}), 0, 'asistente vacio: no es error');
like(join(' ',@{$ca4->{apply_warnings}||[]}), qr/device 10\.0\.0\.150: asistente recalculado, pero vacio/, '... y se avisa');
# Rename with the domain of the profile: the device keeps its own
my $tdr = ibase(); $tdr->{devices}[0]{domain}='es.local'; $tdr->{metrics}[0]{label}='D (tda-00.es.local)';
my ($bkdr) = validate_state(vstate({ kind=>'device', name=>'tda-10', domain=>'local', ip=>'10.0.0.100', from=>{ name=>'tda-00' }, _domain_default=>1 },
	{ kind=>'metric', device=>'tda-10.local', subtype=>'disp_icmp', c_label=>'Nuevo' }));
my ($cdr) = ctx($tdr); my $pldr = make_plan($cdr,$bkdr);
is(join(' | ', map { $_->{text} } @{$pldr->{actions}}),
	'tda-00.es.local -> tda-10.es.local (+ etiquetas de sus metricas) (+ asistente) (+ recarga de traps) | tda-10.es.local disp_icmp: "Disp tda-00 y 10.0.0.100" -> "Nuevo"',
	'renombrar con el dominio por defecto: conserva el suyo');
is(scalar(@{apply_plan($cdr,$pldr)}), 0, '... aplicado');
is("$tdr->{devices}[0]{name}.$tdr->{devices}[0]{domain} $tdr->{metrics}[0]{label}", 'tda-10.es.local D (tda-10.es.local)', '... nombre y etiqueta');
($cdr) = ctx($tdr); my $pldr2 = make_plan($cdr,$bkdr);
is(scalar(@{$pldr2->{actions}}).'/'.scalar(@{$pldr2->{errors}}), '0/0', '... el plan calculado otra vez sale vacio y sin errores');
# Domain only, with other attributes in the same row
my $tdo = ibase();
my ($bkdo) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'es.local', ip=>'10.0.0.100', from=>{ domain=>'local' }, critic=>75 }));
my ($cdo) = ctx($tdo); my $pldo = make_plan($cdo,$bkdo);
is($pldo->{actions}[0]{text}, "tda-00.local -> tda-00.es.local, critic '50' -> '75' (+ etiquetas de sus metricas) (+ critic de sus alertas) (+ asistente) (+ recarga de traps)",
	'cambio de dominio y critic en la misma fila: una accion');
is(scalar(@{apply_plan($cdo,$pldo)}), 0, '... aplicado');
is("$tdo->{devices}[0]{domain}/$tdo->{devices}[0]{critic}/$tdo->{alert_critic}{'alerts:12'}", 'es.local/75/75', '... dominio, critic y alertas');
unlink $RF;

#=== 0021: organizational profiles, additive ===============================================
my $tog = base(); $tog->{orgp} = [ 'Global', 'Tiendas', 'Norte' ]; $tog->{d2op} = [ [ 12, 1, 'default' ] ];
my ($bkog,$eog) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>'tiendas|Global' },
												 { kind=>'device', name=>'tda-50', domain=>'local', ip=>'10.0.0.150', org_profiles=>[ 'Norte' ] }));
is(scalar(@$eog), 0, 'org_profiles: lista o texto con | valido');
my ($cog) = ctx($tog); my $plog = make_plan($cog,$bkog);
is(scalar(@{$plog->{errors}}), 0, '... plan sin errores') or diag(join("\n",@{$plog->{errors}}));
is(join(' | ', map { "$_->{op}: $_->{text}" } @{$plog->{actions}}),
	"update: tda-00.local perfil organizativo + Tiendas | create: tda-50.local 10.0.0.150 snmp=v0 perfiles: Global, Norte (+ asistente)",
	'... alta con sus perfiles; al existente solo se le anade el que le falta (Global ya lo tiene)');
like(CNMControl::Core::plan_text($plog), qr/MODIFICA: device\.org_profiles en 1/, '... MODIFICA lo cuenta');
is(scalar(@{apply_plan($cog,$plog)}), 0, '... aplicado');
is($tog->{csv_orgp}{'10.0.0.150'}, 'Norte', '... el alta lleva el perfil en la columna PERFIL ORGANIZATIVO del CSV (el motor anade Global)');
is(join(' ', map { "$_->[0]:$_->[1]:$_->[2]" } @{$tog->{d2op}}), '12:1:default 12:2:default', '... al existente, la fila del perfil que le faltaba, con su cid');
($cog) = ctx($tog); my $plq2o = make_plan($cog, (validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>'Tiendas' })))[0]);
is(scalar(@{$plq2o->{actions}}), 0, '... repetido: sin cambios (no quita Global ni nada)');
my ($bkxo) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>'Sur' }));
($cog) = ctx($tog);
like(join(' ',@{make_plan($cog,$bkxo)->{errors}}), qr/el perfil organizativo 'Sur' no existe/, 'perfil que no existe: error');
# 0058: org_profiles {"exact": [...]} (B2, B4): Global always; the others, removed
{
	my $te = base(); $te->{orgp} = [ 'Global', 'Tiendas', 'Norte', 'Sur' ]; $te->{d2op} = [ [12,1,'default'], [12,2,'default'], [12,4,'default'] ];
	my $ex = sub { return (validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>{ exact=>[ @_ ] } })))[0]; };
	my ($ce) = ctx($te); my $pe = make_plan($ce, $ex->('Norte'));
	is(scalar(@{$pe->{errors}}), 0, 'org exact: sin errores') or diag(join("\n",@{$pe->{errors}}));
	like($pe->{actions}[0]{text}, qr/perfil organizativo \+ Norte, perfil organizativo - Tiendas, Sur/, 'org exact: anade Norte y quita Tiendas y Sur (Global se queda)');
	like(CNMControl::Core::plan_text($pe), qr/QUITA: device\.org_profiles en 2/, '... y QUITA lo cuenta');
	my $ee = apply_plan($ce,$pe);
	is(scalar(@$ee), 0, 'org exact: apply sin errores') or diag(join("\n",@$ee));
	is(join(' ', sort map { "$_->[1]" } grep { $_->[0]==12 } @{$te->{d2op}}), '1 3', '... queda en Global y Norte');
	my ($ce2) = ctx($te); is(scalar(@{make_plan($ce2, $ex->('Norte'))->{actions}}), 0, '... y el plan repetido sale vacio');
	($ce2) = ctx($te); is(scalar(@{make_plan($ce2, $ex->('Global','Norte'))->{actions}}), 0, 'nombrar Global no cambia nada');
	($ce2) = ctx($te); my $pv = make_plan($ce2, $ex->());
	like($pv->{actions}[0]{text}, qr/perfil organizativo - Norte$/, 'exact vacio: queda solo Global');
	$te->{d2op} = [ [12,2,'default'] ];
	($ce2) = ctx($te); $pv = make_plan($ce2, $ex->('Tiendas'));
	like($pv->{actions}[0]{text}, qr/perfil organizativo \+ Global$/, 'sin Global: el plan lo repone');
	apply_plan($ce2,$pv);
	is(join(' ', sort map { "$_->[1]" } grep { $_->[0]==12 } @{$te->{d2op}}), '1 2', '... y lo escribe');
	$te->{d2op} = [ [12,1,'default'], [12,2,'default'] ];
	($ce2) = ctx($te); $pv = make_plan($ce2, (validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>[ 'Norte' ] })))[0]);
	unlike($pv->{actions}[0]{text}, qr/perfil organizativo -/, 'sin exact: no quita nada (como antes)');
	my (undef,$eo) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>{ exact=>'Norte' } }));
	like(join(' ',@$eo), qr/org_profiles: \{"exact": \[\.\.\.\]\} tiene que llevar una lista/, 'org exact: no es una lista');
	(undef,$eo) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>{ todos=>[] } }));
	like(join(' ',@$eo), qr/org_profiles: clave desconocida 'todos'/, 'org exact: otra clave');
}
# 0058: metric views {"exact": [...]} (B2): out of the static views it is in and not named
{
	my $tm = base();
	push @{$tm->{views}}, { id_cfg_view=>163, name=>'Norte', live_metric=>0, cid=>'default', cid_ip=>'1.1.1.1', nmetrics=>1 },
								 { id_cfg_view=>164, name=>'Viva', live_metric=>1, cid=>'default', cid_ip=>'1.1.1.1', nmetrics=>1 };
	$tm->{v2m} = [ [162,500,12], [163,500,12], [164,500,12] ];
	my $mx = sub { return (validate_state(vstate({ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', views=>shift })))[0]; };
	my ($cm) = ctx($tm); my $pm = make_plan($cm, $mx->({ exact=>['Tiendas'] }));
	is(scalar(@{$pm->{errors}}), 0, 'views exact: sin errores') or diag(join("\n",@{$pm->{errors}}));
	is(join(',', map { "$_->{op}:$_->{view}" } @{$pm->{actions}}), 'view-:Norte', 'views exact: sale de Norte; la viva no se toca');
	like(join(' ',@{$pm->{warnings}}), qr/esta en la vista viva "Viva": no se quita/, '... y lo avisa');
	like(CNMControl::Core::plan_text($pm), qr/sale de la vista "Norte".*QUITA: metric\.view- en 1/s, '... el plan lo dice y QUITA lo cuenta');
	my $em = apply_plan($cm,$pm);
	is(scalar(@$em), 0, 'views exact: apply sin errores') or diag(join("\n",@$em));
	is(join(' ', sort map { $_->[0] } grep { $_->[1]==500 } @{$tm->{v2m}}), '162 164', '... queda en Tiendas y en la viva');
	my ($vn) = grep { $_->{id_cfg_view}==163 } @{$tm->{views}};
	is($vn->{nmetrics}, 0, '... y el contador de Norte al dia');
	my ($cm2) = ctx($tm); my $pm2 = make_plan($cm2, $mx->({ exact=>['Tiendas'] }));
	is(scalar(@{$pm2->{actions}}), 0, '... el plan repetido sale vacio');
	$tm->{v2m} = [ [162,500,12], [163,500,12] ];
	($cm2) = ctx($tm); $pm2 = make_plan($cm2, $mx->(['Tiendas']));
	is(scalar(@{$pm2->{actions}}), 0, 'views sin exact: no saca de ninguna (como antes)');
	($cm2) = ctx($tm); $pm2 = make_plan($cm2, $mx->({ exact=>[] }));
	is(join(',', sort map { $_->{view} } @{$pm2->{actions}}), 'Norte,Tiendas', 'views exact vacio: sale de todas las estaticas');
	my (undef,$ev) = validate_state(vstate({ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', views=>{ exact=>'Tiendas' } }));
	like(join(' ',@$ev), qr/views: \{"exact": \[\.\.\.\]\} tiene que llevar una lista/, 'views exact: no es una lista');
}

my (undef,$exo) = validate_state(vstate({ kind=>'device', name=>'tda-00', domain=>'local', ip=>'10.0.0.100', org_profiles=>'a,b' }));
like(join(' ',@$exo), qr/org_profiles: nombre no admitido 'a,b'/, 'nombre con coma (el motor separa por coma): rechazado');

#=== 0022: SNMP without instances, two phases for new devices, watch ======================
sub sbase {
	my $t = base(); unlink "$CNMControl::Kind::Device::TMP_WEB/syslog.reload";
	$t->{devices}[0]{version} = 2;
	$t->{cfg_snmp} = { mib2_uptime=>[300,1], esp_cpu_mibhost=>[300,3], disk_mibhost=>[300,2], raro=>[300,-1] };
	$t->{alert_type} = { 's_uptime-1'=>'mib2_uptime', 's_icmp-1'=>'disp_icmp' };
	$t->{assist} = { 12=>{ mib2_uptime=>1, disp_icmp=>1 } };
	$t->{snmp_answers} = { '10.0.0.100'=>{ mib2_uptime=>1, esp_cpu_mibhost=>1 }, '10.0.0.150'=>{ mib2_uptime=>1, esp_cpu_mibhost=>1 } };
	return $t;
}
sub splan { my ($t,$opt,@r)=@_; my ($bk,$e) = validate_state(vstate(@r)); return ({ errors=>$e, actions=>[] }) if (@$e);
	my ($c) = ctx($t); $c->{no_assistant}=1 if ($opt->{no_assistant}); return (make_plan($c,$bk), $c); }
my $m = sub { my ($dev,$sub,%x)=@_; return { kind=>'metric', device=>$dev, subtype=>$sub, %x }; };
# Existing device, in its assistant
my $ts = sbase();
my ($pls,$cs) = splan($ts, {}, $m->('tda-00.local','mib2_uptime'));
is(join(' | ', map { "$_->{op}: $_->{text}" } @{$pls->{actions}}).'/'.scalar(@{$pls->{errors}}), 'provision: tda-00.local mib2_uptime (lapse 300)/0', 'SNMP cfg=1 en el asistente del existente: se provisiona');
is(scalar(@{apply_plan($cs,$pls)}), 0, '... aplicado');
my ($pc) = grep { $_->{init}==1 } @{$cs->{provision}->()->{calls}};
is("$pc->{id_dev} $pc->{default} $pc->{fast}", '12 1.300.snmp.mib2_uptime 1', '... una llamada init=1, tipo snmp, con fast=1');
ok((grep { $_->{id_dev}==12 && $_->{name} eq 'mib2_uptime' } @{$ts->{metrics}}), '... la metrica existe');
# Existing device: the errors of the plan
like(join(' ',@{(splan(sbase(), {}, $m->('tda-00.local','esp_cpu_mibhost')))[0]{errors}}), qr/esp_cpu_mibhost no esta en el asistente del dispositivo: no la ofrece/, 'SNMP fuera del asistente: error');
my $tv = sbase(); $tv->{devices}[0]{version}=0;
like(join(' ',@{(splan($tv, {}, $m->('tda-00.local','mib2_uptime')))[0]{errors}}), qr/no tiene SNMP \(version 0\)/, 'dispositivo sin SNMP: error');
my $tn = sbase(); $tn->{assist}={};
like(join(' ',@{(splan($tn, {}, $m->('tda-00.local','mib2_uptime')))[0]{errors}}),
	qr/no tiene asistente calculado: no se sabe si ofrece mib2_uptime\. Calcularlo: \/opt\/crawler\/bin\/prov_device_app_metrics -c default -i 12/, 'sin asistente: error con la orden para calcularlo');
like(join(' ',@{(splan(sbase(), {}, $m->('tda-00.local','disk_mibhost')))[0]{errors}}), qr/disk_mibhost tiene instancias \(SNMP cfg=2\): hace falta "instances"/, 'cfg=2 sin selector: error');
like(join(' ',@{(splan(sbase(), {}, $m->('tda-00.local','raro')))[0]{errors}}), qr/SNMP que no se provisiona \(cfg=-1\)/, 'cfg=-1: error');
my $tl = sbase(); $tl->{assist}={};
my ($pll) = splan($tl, {}, $m->('tda-00.local','mon_icmp'));
is(scalar(@{$pll->{errors}}).'/'.scalar(@{$pll->{actions}}), '0/1', 'latencia sin asistente: se crea igualmente');
like(join(' ',@{$pll->{warnings}}), qr/no tiene asistente calculado/, '... con aviso');
# New device: two phases
my $tw = sbase(); $tw->{snmp_offers} = { '10.0.0.150'=>[ 'mib2_uptime' ] };
my $nd = { kind=>'device', name=>'snmp-01', domain=>'local', ip=>'10.0.0.150', snmp=>{ version=>2, community=>'x' } };
my ($plw,$cw) = splan($tw, {}, $nd, $m->('snmp-01.local','mib2_uptime'), $m->('snmp-01.local','esp_cpu_mibhost', c_label=>'CPU'));
is(scalar(@{$plw->{errors}}), 0, 'equipo nuevo con metricas SNMP: plan sin errores') or diag(join("\n",@{$plw->{errors}}));
is(scalar(grep { $_->{text} =~ /\(pendiente del asistente\)$/ } @{$plw->{actions}}), 2, '... las dos SNMP, pendientes del asistente');
my $ew = apply_plan($cw,$plw);
is(join(' | ',@$ew), 'metric: snmp-01.local esp_cpu_mibhost: no se crea, no esta en el asistente que se acaba de calcular (el dispositivo no la ofrece)',
	'... la que no esta en el asistente recien calculado: error, no se crea');
my @cw = @{$cw->{provision}->()->{calls}};
is(join(' ', map { "$_->{init}".($_->{default} ? ":$_->{default}" : '') } @cw), '10 1:1.300.snmp.mib2_uptime', '... alta con init=10 y despues solo la que ofrece');
ok((grep { $_->{name} eq 'mib2_uptime' && $_->{id_dev}==13 } @{$tw->{metrics}}) && ! (grep { $_->{name} eq 'esp_cpu_mibhost' } @{$tw->{metrics}}), '... creada la una, no la otra (ni su titulo)');
# The engine does not create it: the device does not answer its OID
my $tq = sbase(); $tq->{snmp_offers} = { '10.0.0.150'=>[ 'mib2_uptime' ] }; delete $tq->{snmp_answers}{'10.0.0.150'}{mib2_uptime};
my ($plq,$cq) = splan($tq, {}, $nd, $m->('snmp-01.local','mib2_uptime'));
like(join(' ',@{apply_plan($cq,$plq)}), qr/metric: snmp-01\.local mib2_uptime: el motor no la ha creado; el dispositivo no responde a su OID/, 'el motor no la crea: error que lo dice');
# --no-assistant and version 0
my ($pln,$cn) = splan(sbase(), { no_assistant=>1 }, $nd, $m->('snmp-01.local','mib2_uptime'));
like(join(' ',@{$pln->{errors}}), qr/metrica SNMP para un dispositivo que se da de alta sin asistente: quitar --no-assistant/, '--no-assistant con metricas SNMP: error');
my ($pln2,$cn2) = splan(sbase(), { no_assistant=>1 }, $nd, $m->('snmp-01.local','disp_icmp'));
is(scalar(@{$pln2->{errors}}), 0, '--no-assistant con latencia: sin errores');
like($pln2->{actions}[0]{text}, qr/\(sin asistente\)$/, '... el alta lo anuncia');
is(scalar(@{apply_plan($cn2,$pln2)}), 0, '... aplicado');
is(join(' ', map { $_->{init} } @{$cn2->{provision}->()->{calls}}), '11 1', '... alta con init=11');
is(scalar(@{$cn2->{apply_warnings}||[]}), 0, '... y sin aviso de asistente (no hay)');
my ($pl0) = splan(sbase(), {}, { %$nd, snmp=>{ version=>0 } }, $m->('snmp-01.local','mib2_uptime'));
like(join(' ',@{$pl0->{errors}}), qr/se da de alta sin SNMP \(version 0\)/, 'alta sin SNMP con metrica SNMP: error');
# watch
my $tk = sbase();
my ($plk,$ck) = splan($tk, {}, $m->('tda-00.local','disp_icmp', watch=>'s_icmp-1'));
is($plk->{actions}[0]{text}, "tda-00.local disp_icmp: watch (sin monitor) -> 's_icmp-1' (+ workset)", 'watch a una metrica existente: accion con workset');
is(scalar(@{apply_plan($ck,$plk)}), 0, '... aplicado');
is($tk->{metrics}[0]{watch}.' '.$tk->{tpl_watch}{'12|disp_icmp'}, 's_icmp-1 s_icmp-1', '... en metrics y en la plantilla');
is_deeply($tk->{ws}, [ 'subtables', 'work:12:default', 'consolidate' ], '... y workset del equipo');
my ($plk2) = splan($tk, {}, $m->('tda-00.local','disp_icmp', watch=>'s_icmp-1'));
is(scalar(@{$plk2->{actions}}), 0, '... repetido: sin cambios');
delete $tk->{ws};
my ($plk3,$ck3) = splan($tk, {}, $m->('tda-00.local','disp_icmp', watch=>'-'));
is($plk3->{actions}[0]{text}, "tda-00.local disp_icmp: watch 's_icmp-1' -> (sin monitor) (+ workset)", "watch '-': quita el monitor");
like(CNMControl::Core::plan_text($plk3), qr/MODIFICA: metric\.watch en 1/, '... MODIFICA lo cuenta');
is(scalar(@{apply_plan($ck3,$plk3)}), 0, '... aplicado');
is($tk->{metrics}[0]{watch}.' '.$tk->{tpl_watch}{'12|disp_icmp'}, '0 0', "... queda '0', como 'excluir' en la consola");
my ($plk4) = splan($tk, {}, $m->('tda-00.local','disp_icmp', watch=>undef));
is(scalar(@{$plk4->{actions}}), 0, 'watch null sobre una metrica sin monitor: sin cambios');
like(join(' ',@{(splan(sbase(), {}, $m->('tda-00.local','disp_icmp', watch=>'s_nada')))[0]{errors}}), qr/el monitor 's_nada' no existe para disp_icmp \(ni como identificador ni como causa/, 'monitor que no existe: error');
like(join(' ',@{(splan(sbase(), {}, $m->('tda-00.local','disp_icmp', watch=>'s_uptime-1')))[0]{errors}}), qr/el monitor 's_uptime-1' es de la metrica 'mib2_uptime', no de 'disp_icmp'/, 'monitor de otra metrica: error');
my $tk5 = sbase();
my ($plk5,$ck5) = splan($tk5, {}, $m->('tda-00.local','mib2_uptime', watch=>'s_uptime-1'));
is(join(' | ', map { $_->{op} } @{$plk5->{actions}}), 'provision | watch', 'metrica nueva con monitor: provision y despues watch');
is(scalar(@{apply_plan($ck5,$plk5)}), 0, '... aplicado');
is((grep { $_->{name} eq 'mib2_uptime' } @{$tk5->{metrics}})[0]{watch}, 's_uptime-1', '... la metrica recien creada con su monitor');

#=== 0023: empty assistant vs not computed ===================================================
my $te = sbase(); $te->{assist}={}; $te->{apps}={ 12=>6 };
like(join(' ',@{(splan($te, {}, $m->('tda-00.local','mib2_uptime')))[0]{errors}}), qr/el asistente del dispositivo esta vacio: no ofrece ninguna metrica \(responde en su IP\?\)/,
	'asistente calculado pero vacio (hay aplicaciones): lo dice, sin pedir que se calcule');
my ($ple) = splan($te, {}, $m->('tda-00.local','mon_icmp'));
like(join(' ',@{$ple->{warnings}}), qr/el asistente del dispositivo esta vacio \(no responde\?\); mon_icmp se creara igualmente/, '... y para latencia, el aviso');
my $tz = sbase(); $tz->{snmp_offers}={};
my ($plz,$cz) = splan($tz, {}, $nd, $m->('snmp-01.local','mib2_uptime'));
like(join(' ',@{apply_plan($cz,$plz)}), qr/no esta en el asistente que se acaba de calcular \(el dispositivo no la ofrece; el asistente ha salido vacio: responde en su IP\?\)/,
	'alta: asistente recien calculado y vacio: el error lo dice');
($plz) = splan($tz, {}, $nd, $m->('snmp-01.local','mib2_uptime'));
like(join(' ',@{$plz->{errors}}), qr/el asistente del dispositivo esta vacio/, '... y el plan repetido ya no dice que no esta calculado');

#=== 0017: the c_label of the profile does not replace an existing title =====================
my $tlb = base(); push @{$tlb->{metrics}}, { id_metric=>501, id_dev=>12, name=>'mon_icmp', status=>'0', c_label=>'' };
my ($bklb) = validate_state(vstate(
	{ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', c_label=>'Plantilla', _label_default=>1 },
	{ kind=>'metric', device=>'tda-00.local', subtype=>'mon_icmp',  c_label=>'Plantilla mon', _label_default=>1 }));
my ($clb) = ctx($tlb); my $pllb = make_plan($clb,$bklb);
is(join(' | ', map { $_->{text} } @{$pllb->{actions}}), 'tda-00.local mon_icmp: (vacio) -> "Plantilla mon"',
	'plantilla del perfil: no toca un titulo que ya existe; si pone el de una metrica sin titulo');
my ($bklx) = validate_state(vstate({ kind=>'metric', device=>'tda-00.local', subtype=>'disp_icmp', c_label=>'Explicito' }));
($clb) = ctx($tlb);
is(join(' | ', map { $_->{text} } @{make_plan($clb,$bklx)->{actions}}), 'tda-00.local disp_icmp: "viejo" -> "Explicito"', 'titulo explicito: cambia el que existe');
my ($bkln) = validate_state(vstate({ kind=>'device', name=>'nuevo-09', domain=>'local', ip=>'10.0.9.9' },
	{ kind=>'metric', device=>'nuevo-09.local', subtype=>'disp_icmp', c_label=>'Plantilla nueva', _label_default=>1 }));
($clb) = ctx($tlb);
like(join(' | ', map { $_->{text} } @{make_plan($clb,$bkln)->{actions}}), qr/nuevo-09\.local disp_icmp: \(vacio\) -> "Plantilla nueva"/, 'plantilla en una metrica nueva: se pone');

#=== 0024: SNMP metrics with instances (cfg 2) =============================================
{
sub instbase {
	my $t = sbase();
	$t->{cfg_snmp}{disk_mibhost} = [300, 2, '', 'USO DE DISCO'];
	$t->{cfg_snmp}{mib2_glob_ifstat} = [300, 2, 'TABLE(MATCH)(up,up)', 'ESTADO GLOBAL'];
	$t->{alert_type}{'s_disk-1'} = 'disk_mibhost';
	$t->{assist}{12}{disk_mibhost} = 1;
	my $f = '(tda-00.local)';
	$t->{tpl} = [ { id_template_metric=>70, id_dev=>12, subtype=>'disk_mibhost', lapse=>300, id_dest=>12, rows=>[
		{ iid=>'1', label=>"USO DE DISCO / $f",                   status=>'0', watch=>'0', mname=>'disk_mibhost-1', hiid=>substr(Digest::MD5::md5_hex('1'),0,20) },
		{ iid=>'2', label=>"USO DE DISCO /boot $f",               status=>'1', watch=>'0', mname=>'disk_mibhost-2', hiid=>substr(Digest::MD5::md5_hex('2'),0,20) },
		{ iid=>'3', label=>"USO DE DISCO C:\\\\ Label:OS $f",      status=>'1', watch=>'0', mname=>'disk_mibhost-3', hiid=>substr(Digest::MD5::md5_hex('3'),0,20) } ] } ];
	$t->{seq_tpl} = 70;
	$t->{device_inst}{12}{disk_mibhost} = { 1=>"USO DE DISCO / $f", 2=>"USO DE DISCO /boot $f", 3=>"USO DE DISCO C:\\ Label:OS $f" };
	push @{$t->{metrics}}, { id_metric=>600, id_dev=>12, name=>'disk_mibhost-1', status=>'0', c_label=>undef, watch=>'0' };
	return $t;
}
my $di = sub { my (%x)=@_; return { kind=>'metric', device=>'tda-00.local', subtype=>'disk_mibhost', %x }; };
# a) From the template: activate two inactive instances by their key, with monitor and view
my $tin = instbase();
my ($plin,$cin) = splan($tin, {}, $di->(instances=>{ key=>['/boot','C:'] }, watch=>'s_disk-1', views=>['Tiendas']));
is(scalar(@{$plin->{errors}}), 0, 'instancias por clave: plan sin errores') or diag(join("\n",@{$plin->{errors}}));
is(join(' | ', map { "$_->{op}: $_->{text}" } @{$plin->{actions}}),
	"instance: tda-00.local disk_mibhost '/boot' (iid 2) \"USO DE DISCO /boot (tda-00.local)\" (activar) watch 's_disk-1' | "
  ."view+: tda-00.local disk_mibhost '/boot' (iid 2) -> vista \"Tiendas\" | "
  ."instance: tda-00.local disk_mibhost 'C:' (iid 3) \"USO DE DISCO C:\\\\ Label:OS (tda-00.local)\" (activar) watch 's_disk-1' | "
  ."view+: tda-00.local disk_mibhost 'C:' (iid 3) -> vista \"Tiendas\"", '... cada instancia, con su clave, su iid y su etiqueta');
like(join(' ',@{$plin->{warnings}}), qr/revisa toda la plantilla del dispositivo \(modo 0\) y borra sus metricas en azul/, '... y el aviso del modo 0');
is(scalar(@{$tin->{discovered}||[]}), 0, '... sin preguntar al dispositivo (estaba en la plantilla)');
is(scalar(@{apply_plan($cin,$plin)}), 0, '... aplicado');
my @c0 = grep { $_->{init}==0 } @{$cin->{provision}->()->{calls}};
is(join(' ', map { "$_->{id_dev}:$_->{fast}" } @c0), '12:1', '... una provision en modo 0 con fast=1');
is(join(' ', map { "$_->{iid}:$_->{status}:$_->{watch}" } @{$tin->{tpl}[0]{rows}}), '1:0:0 2:0:s_disk-1 3:0:s_disk-1', '... la plantilla: activas, con su monitor; la que ya estaba, intacta');
is(join(' ', map { "$_->{name}:$_->{watch}" } grep { $_->{name} =~ /^disk_mibhost-[23]$/ } @{$tin->{metrics}}), 'disk_mibhost-2:s_disk-1 disk_mibhost-3:s_disk-1', '... sus metricas, con el monitor');
is(scalar(grep { $_->[0]==162 } @{$tin->{v2m}}), 2, '... y en la vista');
my ($plin2) = splan($tin, {}, $di->(instances=>{ key=>['/boot','C:'] }, watch=>'s_disk-1', views=>['Tiendas']));
is(scalar(@{$plin2->{actions}}).'/'.scalar(@{$plin2->{errors}}), '0/0', '... repetido: sin cambios');
# b) An active instance with its metric: only its monitor
my ($plw2,$cw2) = splan($tin, {}, $di->(instances=>{ key=>['/'] }, watch=>'s_disk-1'));
is(join(' | ', map { "$_->{op}: $_->{text}" } @{$plw2->{actions}}), "watch: tda-00.local disk_mibhost '/' (iid 1): watch (sin monitor) -> 's_disk-1' (+ workset)", 'instancia activa: solo el monitor');
is(scalar(@{apply_plan($cw2,$plw2)}), 0, '... aplicado');
is((grep { $_->{name} eq 'disk_mibhost-1' } @{$tin->{metrics}})[0]{watch}.' '.$tin->{tpl}[0]{rows}[0]{watch}, 's_disk-1 s_disk-1', '... en la metrica y en su fila de la plantilla');
is(scalar(grep { $_->{init}==0 } @{$cw2->{provision}->()->{calls}}), 0, '... sin provisionar');
# c) The selectors
my $sel = sub { my ($t,$i)=@_; my ($p)=splan($t, {}, $di->(instances=>$i)); return $p; };
is(scalar(grep { $_->{op} eq 'instance' } @{$sel->(instbase(), { all=>1 })->{actions}}), 2, '{"all": true}: las dos inactivas (la activa ya tiene su metrica)');
is(join(' ', map { $_->{iid} } grep { $_->{op} eq 'instance' } @{$sel->(instbase(), { label_like=>'boot' })->{actions}}), '2', 'label_like');
is(join(' ', map { $_->{iid} } grep { $_->{op} eq 'instance' } @{$sel->(instbase(), { iid=>['3'] })->{actions}}), '3', 'iid');
like(join(' ',@{$sel->(instbase(), { key=>['D:'] })->{errors}}), qr/la clave 'D:' no corresponde a ninguna instancia del dispositivo \(hay: '\/', '\/boot', 'C:'\)/, 'clave que no esta: error, con las que hay');
my $pm = $sel->(instbase(), { key=>['D:','C:'], missing=>'warn' });
is(scalar(@{$pm->{errors}}).' '.join(' ', map { $_->{iid} } grep { $_->{op} eq 'instance' } @{$pm->{actions}}), '0 3', '"missing": "warn": la que esta se activa');
like(join(' ',@{$pm->{warnings}}), qr/la clave 'D:' no corresponde/, '... y la que falta es un aviso');
like(join(' ',@{$sel->(instbase(), { iid=>['9'] })->{errors}}), qr/la instancia iid '9' no existe/, 'iid que no esta: error');
like(join(' ',@{$sel->(instbase(), { label_like=>'^nada' })->{errors}}), qr/ninguna instancia casa con label_like/, 'label_like sin ninguna: error');
my $ta = instbase(); push @{$ta->{tpl}[0]{rows}}, { iid=>'4', label=>'USO DE DISCO /boot (tda-00.local)', status=>'1', watch=>'0', mname=>'disk_mibhost-4', hiid=>'x' };
like(join(' ',@{$sel->($ta, { key=>['/boot'] })->{errors}}), qr/la clave '\/boot' corresponde a 2 instancias \(iid 2, 4\): afinar con label_like o con iid/, 'clave que corresponde a dos: error');
my ($pdup) = splan(instbase(), {}, $di->(instances=>{ key=>['C:'] }), $di->(instances=>{ iid=>['3'] }));
like(join(' ',@{$pdup->{errors}}), qr/la instancia iid 3 \('C:'\) ya la pide otro recurso/, 'la misma instancia en dos recursos: error');
my $tr = instbase(); $tr->{cfg_snmp}{traffic_mibii_if} = [300, 2, '', 'TRAFICO EN INTERFAZ'];
$tr->{tpl}[0]{subtype}='traffic_mibii_if'; $tr->{tpl}[0]{rows} = [ { iid=>'5', label=>'TRAFICO EN INTERFAZ  eth0 (tda-00.local)', status=>'1', watch=>'0', mname=>'traffic_mibii_if-5', hiid=>'y' } ];
is(join(' ', map { $_->{iid} } grep { $_->{op} eq 'instance' } @{(splan($tr, {}, { kind=>'metric', device=>'tda-00.local', subtype=>'traffic_mibii_if', instances=>{ key=>['eth0'] } }))[0]{actions}}), '5',
	'interfaz: la clave es su nombre (dos espacios en la etiqueta)');
# d) A device without that subtype in its template: asked to the device, without writing
my $td = instbase(); $td->{tpl} = []; $td->{seq_tpl}=80;
my ($pld,$cd) = splan($td, {}, $di->(instances=>{ key=>['C:'] }));
is(join(' ',@{$td->{discovered}||[]}), '12:disk_mibhost', 'sin plantilla de ese subtipo: se pregunta al dispositivo');
like($pld->{actions}[0]{text}, qr/'C:' \(iid 3\) "USO DE DISCO C:\\ Label:OS \(tda-00\.local\)" \(nueva en la plantilla, leida del dispositivo\)/, '... y el plan lo dice');
is(scalar(@{$td->{tpl}}), 0, '... sin escribir nada en el plan');
is(scalar(@{apply_plan($cd,$pld)}), 0, '... aplicado');
is(join(' ', map { "$_->{id_dev}:$_->{subtype}:$_->{id_dest}:".join(',', map { "$_->{iid}/$_->{status}" } sort { $a->{iid} <=> $b->{iid} } @{$_->{rows}}) } @{$td->{tpl}}),
	'12:disk_mibhost:12:1/1,2/1,3/0', '... la plantilla creada: la pedida activa; el motor anade las demas inactivas');
ok((grep { $_->{name} eq 'disk_mibhost-3' } @{$td->{metrics}}), '... y su metrica');
# e) The device does not answer: the plan says so; the engine does not create it: the apply says so
my $tx = instbase(); $tx->{tpl}=[]; $tx->{snmp_down}{'10.0.0.100'}=1;
like(join(' ',@{(splan($tx, {}, $di->(instances=>{ key=>['C:'] })))[0]{errors}}), qr/no se pueden leer las instancias del dispositivo: el dispositivo no responde a la tabla SNMP del subtipo/, 'no responde: error en el plan');
my $ty = instbase(); my ($ply,$cy) = splan($ty, {}, $di->(instances=>{ key=>['C:'] }));
$ty->{snmp_down}{'10.0.0.100'}=1;
like(join(' ',@{apply_plan($cy,$ply)}), qr/metric: tda-00\.local disk_mibhost-3: el motor no ha creado la metrica de la instancia; la plantilla la deja activa/, 'deja de responder antes del apply: error que lo dice');
# f) The template fails: undone, and no provisioning
my $tf = instbase(); my ($plf,$cf) = splan($tf, {}, $di->(instances=>{ key=>['C:'] })); $tf->{tpl}=[]; $tf->{seq_tpl}=90; $tf->{fail_tpl}=1;
like(join(' ',@{apply_plan($cf,$plf)}), qr/plantilla del dispositivo 12 \(deshecho\): simulated template failure/, 'fallo al escribir la plantilla: deshecho');
is(scalar(grep { $_->{init}==0 } @{$cf->{provision}->()->{calls}}), 0, '... y sin provision');
# g) A new device: its instances, after the creation
my $tn2 = instbase(); $tn2->{snmp_offers} = { '10.0.0.150'=>[ 'disk_mibhost' ] };
$tn2->{device_inst}{13}{disk_mibhost} = { 7=>'USO DE DISCO / (snmp-01.local)', 8=>'USO DE DISCO /var (snmp-01.local)' };
my ($pln3,$cn3) = splan($tn2, {}, $nd, { kind=>'metric', device=>'snmp-01.local', subtype=>'disk_mibhost', instances=>{ key=>['/var'] }, views=>['Tiendas'] });
is(scalar(@{$pln3->{errors}}), 0, 'equipo nuevo con instancias: plan sin errores') or diag(join("\n",@{$pln3->{errors}}));
like(join(' | ', map { $_->{text} } @{$pln3->{actions}}), qr/snmp-01\.local disk_mibhost: instancias \(clave '\/var'\), se buscan en el dispositivo tras el alta/, '... se buscan tras el alta');
is(scalar(@{apply_plan($cn3,$pln3)}), 0, '... aplicado');
ok((grep { $_->{name} eq 'disk_mibhost-8' && $_->{id_dev}==13 } @{$tn2->{metrics}}) && ! (grep { $_->{name} eq 'disk_mibhost-7' } @{$tn2->{metrics}}), '... la pedida, y solo esa');
my ($m8) = grep { $_->{name} eq 'disk_mibhost-8' } @{$tn2->{metrics}};
ok((grep { $_->[0]==162 && $_->[1]==$m8->{id_metric} } @{$tn2->{v2m}}), '... en su vista');
# 0058: an instance out of a view with "views": {"exact": []}
{
	my ($pex,$cex) = splan($tn2, {}, { kind=>'metric', device=>'snmp-01.local', subtype=>'disk_mibhost', instances=>{ key=>['/var'] }, views=>{ exact=>[] } });
	is(scalar(@{$pex->{errors}}), 0, 'instancia, views exact vacio: sin errores') or diag(join("\n",@{$pex->{errors}}));
	is(join(',', map { "$_->{op}:".($_->{mname}//'').":$_->{view}" } grep { $_->{op} =~ /^view/ } @{$pex->{actions}}), 'view-:disk_mibhost-8:Tiendas', '... la instancia sale de su vista');
	is(scalar(@{apply_plan($cex,$pex)}), 0, '... aplicado');
	ok(! (grep { $_->[0]==162 && $_->[1]==$m8->{id_metric} } @{$tn2->{v2m}}), '... y ya no esta en la vista');
}
my $tn4 = instbase(); $tn4->{snmp_offers} = { '10.0.0.150'=>[ 'disk_mibhost' ] }; $tn4->{device_inst}{13}{disk_mibhost} = { 7=>'USO DE DISCO / (snmp-01.local)' };
my ($pln4,$cn4) = splan($tn4, {}, $nd, { kind=>'metric', device=>'snmp-01.local', subtype=>'disk_mibhost', instances=>{ key=>['/var'] } });
like(join(' ',@{apply_plan($cn4,$pln4)}), qr/metric: snmp-01\.local disk_mibhost: la clave '\/var' no corresponde a ninguna instancia/, '... la clave que el nuevo no tiene: error en el apply');
my $tn5 = instbase(); $tn5->{snmp_offers} = { '10.0.0.150'=>[] };
my ($pln5,$cn5) = splan($tn5, {}, $nd, { kind=>'metric', device=>'snmp-01.local', subtype=>'disk_mibhost', instances=>{ all=>1 } });
like(join(' ',@{apply_plan($cn5,$pln5)}), qr/disk_mibhost: no se crea, no esta en el asistente que se acaba de calcular/, '... fuera de su asistente: no se busca');
is(scalar(@{$tn5->{discovered}||[]}), 0, '... ni se pregunta al dispositivo');
# h) A cfg 2 subtype TABLE: one metric, as cfg 1 and 3
my $tt = instbase(); $tt->{assist}{12}{mib2_glob_ifstat}=1; $tt->{snmp_answers}{'10.0.0.100'}{mib2_glob_ifstat}=1;
my ($plt,$ct) = splan($tt, {}, $m->('tda-00.local','mib2_glob_ifstat'));
is(join(' | ', map { "$_->{op}: $_->{text}" } @{$plt->{actions}}), 'provision: tda-00.local mib2_glob_ifstat (lapse 300)', 'cfg=2 TABLE: una metrica, sin selector');
like(join(' ',@{(splan(instbase(), {}, $m->('tda-00.local','mib2_glob_ifstat', instances=>{ all=>1 })))[0]{errors}}), qr/"instances" solo vale para metricas SNMP con instancias/, '... con selector: error');
# i) Validation
my @vi = (
	[ { c_label=>'Disco {instance}' },                   qr/\{instance\} en el titulo de una metrica sin instancias/ ],
	[ { instances=>{ key=>[] } },                        qr/instances\.key tiene que ser una lista/ ],
	[ { instances=>{ key=>['C:',''] } },                 qr/instances\.key: cada elemento, un texto no vacio/ ],
	[ { instances=>{ all=>1, missing=>'warn' } },       qr/instances\.missing no vale con "all"/ ],
	[ { instances=>{ key=>['C:'], missing=>'si' } },     qr/instances\.missing: "warn" o "error"/ ],
	[ { instances=>{ key=>['C:'], iid=>['1'] } },        qr/un objeto con "all", "key", "label_like" o "iid"/ ],
	[ { instances=>{ all=>0 } },                         qr/instances\.all tiene que ser true/ ],
);
foreach my $v (@vi) { my (undef,$e) = validate_state(vstate($di->(%{$v->[0]}))); like(join(' ',@$e), $v->[1], "validacion: $v->[1]"); }
like(join(' ',@{(splan(instbase(), {}, $m->('tda-00.local','mib2_uptime', instances=>{ key=>['x'] })))[0]{errors}}), qr/"instances" solo vale para metricas SNMP con instancias/, 'selector en cfg=1: error');
}

#=== 0025: export and new profile ==========================================================
{
sub xbase {
	my $t = instbase();
	@{$t->{devices}[0]}{qw(type critic status)} = ('Router', 75, 0);
	$t->{types} = ['Router'];
	$t->{metrics}[0]{c_label} = 'Disp tda-00 y 10.0.0.100';
	$t->{metrics}[0]{watch} = 's_icmp-1';
	unshift @{$t->{tpl}}, { id_template_metric=>60, id_dev=>12, type=>'latency', subtype=>'disp_icmp', lapse=>60, id_dest=>12, rows=>[
		{ iid=>'ALL', label=>'Disponibilidad (tda-00.local)', status=>'0', watch=>'s_icmp-1', mname=>'disp_icmp', hiid=>'a' } ] };
	push @{$t->{tpl}}, { id_template_metric=>61, id_dev=>12, type=>'latency', subtype=>'mon_icmp', lapse=>300, id_dest=>12, rows=>[
		{ iid=>'ALL', label=>'Servicio (tda-00.local)', status=>'1', watch=>'0', mname=>'mon_icmp', hiid=>'b' } ] };
	# a second active disk with a monitor, and an interface with no name (cannot be copied)
	$t->{tpl}[1]{rows}[2]{status}='0'; $t->{tpl}[1]{rows}[2]{watch}='s_disk-1';
	push @{$t->{metrics}}, { id_metric=>601, id_dev=>12, name=>'disk_mibhost-3', status=>'0', c_label=>'Disco C de tda-00', watch=>'s_disk-1' };
	$t->{cfg_snmp}{traffic_mibii_if} = [300, 2, '', 'TRAFICO EN INTERFAZ'];
	push @{$t->{tpl}}, { id_template_metric=>62, id_dev=>12, subtype=>'traffic_mibii_if', lapse=>300, id_dest=>12, rows=>[
		{ iid=>'7', label=>'TRAFICO EN INTERFAZ   (tda-00.local)', status=>'0', watch=>'0', mname=>'traffic_mibii_if-7', hiid=>'c' } ] };
	push @{$t->{metrics}}, { id_metric=>602, id_dev=>12, name=>'traffic_mibii_if-7', status=>'0', c_label=>undef, watch=>'0' };
	$t->{custom}{'10.0.0.100'} = { PROVEEDOR=>'ACME', 'CNM-METRICS'=>'-' };
	$t->{orgp} = ['Global','Tiendas']; $t->{d2op} = [ [12,1,'default'], [12,2,'default'] ];
	return $t;
}
my $tx = xbase(); my ($cx) = ctx($tx);
my ($R) = CNMControl::Instances::rules();
my ($snap,$se) = CNMControl::Export::snapshot($cx, 'tda-00.local');
is($se, undef, 'export: el dispositivo, por nombre.dominio');
is((CNMControl::Export::snapshot($cx, '10.0.0.100'))[0]{dev}{id_dev}, 12, '... y por IP');
like((CNMControl::Export::snapshot($cx, 'nadie.local'))[1], qr/no hay ningun dispositivo 'nadie\.local'/, '... uno que no existe: error');
my ($res,$xw) = CNMControl::Export::build($snap, $R, 0);
my $J = JSON->new->canonical(1);
is($J->encode($res->[0]), '{"critic":"75","domain":"local","fields":{"Proveedor":"ACME"},"ip":"10.0.0.100","kind":"device","name":"tda-00","org_profiles":["Tiendas"],"status":"0","type":"Router"}',
	'export: el dispositivo, sin SNMP (version 2), sin Global y sin los campos vacios');
is(join(' | ', map { $J->encode($_) } @$res[1..$#$res]),
	'{"device":"tda-00.local","instances":{"key":["/"]},"kind":"metric","subtype":"disk_mibhost"} | '
  .'{"c_label":"Disco C de tda-00","device":"tda-00.local","instances":{"key":["C:"]},"kind":"metric","subtype":"disk_mibhost","watch":"s_disk-1"} | '
  .'{"c_label":"Disp tda-00 y 10.0.0.100","device":"tda-00.local","kind":"metric","subtype":"disp_icmp","watch":"s_icmp-1"}',
	'... las metricas activas: latencia con su titulo y monitor; instancias por clave, una por monitor; no la inactiva; un titulo sin su clave, tal cual');
my $xws = join(' | ',@$xw);
like($xws, qr/SNMP \(version 2\) no se exporta: la community no se escribe nunca/, '... aviso: sin SNMP');
like($xws, qr/traffic_mibii_if: la instancia iid 7 .* no tiene texto: no se puede copiar por clave/, '... aviso: la interfaz sin nombre');
unlike($xws, qr/titulos de instancias no se exportan/, '... los titulos de instancias ya se exportan');
unlike($J->encode($res), qr/community|geodata|views/, '... ni community, ni geodata, ni vistas');
# The export, applied to the same device: no changes
my ($bkx,$ex) = validate_state({ version=>1, resources=>$res });
is(scalar(@$ex), 0, '... es un estado valido') or diag(join("\n",@$ex));
my $plx = make_plan($cx,$bkx);
is(scalar(@{$plx->{actions}}).'/'.scalar(@{$plx->{errors}}), '0/0', '... y con plan -f sobre el mismo dispositivo: sin cambios') or diag(join("\n", map { $_->{text} } @{$plx->{actions}}), @{$plx->{errors}});
my $t0 = xbase(); $t0->{devices}[0]{version}=0; my ($c0) = ctx($t0);
my ($r0,$w0) = CNMControl::Export::build((CNMControl::Export::snapshot($c0,'tda-00.local'))[0], $R, 0);
is($J->encode($r0->[0]{snmp}).' '.scalar(grep { /SNMP/ } @$w0), '{"version":0} 0', 'export de un equipo sin SNMP: version 0, que no es un secreto, y sin aviso');
# 0047: a v3 device exports its profile by name (V6); the profile carries it too
my $tv = xbase(); $tv->{v3} = { 7=>'perfil-a' }; @{$tv->{devices}[0]}{qw(version community)} = (3,'7'); my ($cv) = ctx($tv);
my ($sv) = CNMControl::Export::snapshot($cv,'tda-00.local');
my ($rv,$wv) = CNMControl::Export::build($sv, $R, 0);
is($J->encode($rv->[0]{snmp}).' '.scalar(grep { /SNMP/ } @$wv), '{"profile":"perfil-a","version":3} 0', 'export v3: version 3 y el nombre del perfil, sin aviso');
my ($bv) = validate_state({ version=>1, resources=>$rv }); ($cv) = ctx($tv);
my $pv = make_plan($cv,$bv);
is(scalar(@{$pv->{actions}}).'/'.scalar(@{$pv->{errors}}), '0/0', '... y aplicado al mismo dispositivo: sin cambios') or diag(join("\n", map { $_->{text} } @{$pv->{actions}}), @{$pv->{errors}});
my ($rvp,$wvp) = CNMControl::Export::build($sv, $R, 1); my $pvp = CNMControl::Export::profile($sv, $rvp, '05-12-2026');
is($J->encode($rvp->[0]{snmp}), '{"profile":"perfil-a","version":3}', 'perfil de un equipo v3: con su perfil SNMPv3');
unlike(join(' ',@$wvp).' '.$pvp->{descr}, qr/version y community/, '... sin pedir version y community en el inventario');
$tv->{devices}[0]{community}='99'; ($cv) = ctx($tv);
($rv,$wv) = CNMControl::Export::build((CNMControl::Export::snapshot($cv,'tda-00.local'))[0], $R, 0);
ok((! exists $rv->[0]{snmp}) && grep({ /SNMP version 3 con un perfil que no existe/ } @$wv), 'export v3 con un perfil que no existe: sin snmp, con aviso');
# A key shared by two instances of the origin: left out
my $tz = xbase(); push @{$tz->{tpl}[1]{rows}}, { iid=>'9', label=>'USO DE DISCO / (tda-00.local)', status=>'1', watch=>'0', mname=>'disk_mibhost-9', hiid=>'z' };
my ($cz) = ctx($tz);
my ($rz,$wz) = CNMControl::Export::build((CNMControl::Export::snapshot($cz,'tda-00.local'))[0], $R, 0);
like(join(' ',@$wz), qr/disk_mibhost: la clave '\/' corresponde a 2 instancias del origen: no se copia por clave \(iid 1\)/, 'clave repetida en el origen: aviso, y no se copia');
# new profile
my ($rp,$pw) = CNMControl::Export::build($snap, $R, 1);
my $prof = CNMControl::Export::profile($snap, $rp, '30-11-2026');
is($J->encode($rp->[0]), '{"critic":"75","domain":"{domain}","fields":{"Proveedor":"ACME"},"ip":"{ip}","kind":"device","name":"{name}","org_profiles":["Tiendas"],"status":"0","type":"Router"}',
	'perfil: el dispositivo con {name}, {domain} e {ip}');
my ($rpd) = grep { $_->{subtype} && $_->{subtype} eq 'disp_icmp' } @$rp;
is($rpd->{c_label}.' / '.$rpd->{device}, 'Disp {name} y {ip} / {name}.{domain}', '... el titulo, con el nombre y la IP como parametros');
like(join(' ',@$pw), qr/el origen tiene SNMP version 2: la community no se escribe nunca; el inventario tiene que dar las columnas version y community/, '... aviso: SNMP en el inventario');
like($prof->{descr}, qr/Inventario: name;ip y, si hace falta, domain, version y community \(el origen tiene SNMP version 2\)/, '... y lo dice su descripcion');
is($prof->{parameters}{domain}{default}, 'local', '... dominio por defecto, el del origen');
my ($pp,$pe) = check_profile($J->decode($J->encode($prof)));
is($pe, undef, '... es un perfil valido');
# The profile with the origin as inventory: no changes
my ($rows,$e2) = parse_inventory("name;ip\ntda-00;10.0.0.100\n", $pp, {});
my ($rr,$e3) = expand($pp,$rows,'origen');
my ($bkp,$ep) = validate_state({ version=>1, resources=>$rr });
is(scalar(@$e2).scalar(@$e3).scalar(@$ep), '000', '... el origen como inventario: estado valido') or diag(join("\n",@$e2,@$e3,@$ep));
my ($cp) = ctx($tx);
my $plp = make_plan($cp,$bkp);
is(scalar(@{$plp->{actions}}).'/'.scalar(@{$plp->{errors}}), '0/0', '... y sin cambios sobre el origen') or diag(join("\n", map { $_->{text} } @{$plp->{actions}}), @{$plp->{errors}});
# The profile on a new device, with SNMP from the inventory
my $tn = xbase(); $tn->{snmp_offers} = { '10.0.0.150'=>[ 'disk_mibhost' ] }; $tn->{responds}{'10.0.0.150'}=1;
$tn->{device_inst}{13}{disk_mibhost} = { 4=>'USO DE DISCO / (tda-50.local)', 5=>'USO DE DISCO C:\\ Label:SISTEMA (tda-50.local)', 6=>'USO DE DISCO /tmp (tda-50.local)' };
my ($rows2) = parse_inventory("name;ip;version;community\ntda-50;10.0.0.150;2;x\n", $pp, {});
my ($rr2) = expand($pp,$rows2,'inv');
my ($bkn,$en) = validate_state({ version=>1, resources=>$rr2 });
is(scalar(@$en), 0, 'perfil en un equipo nuevo: estado valido') or diag(join("\n",@$en));
my ($cn) = ctx($tn); my $pln = make_plan($cn,$bkn);
is(scalar(@{$pln->{errors}}), 0, '... plan sin errores') or diag(join("\n",@{$pln->{errors}}));
is(scalar(@{apply_plan($cn,$pln)}), 0, '... aplicado');
my %mn = map { $_->{name} => $_ } grep { $_->{id_dev}==13 } @{$tn->{metrics}};
is(join(' ', sort keys %mn), 'disk_mibhost-4 disk_mibhost-5 disp_icmp', '... con su latencia y sus discos / y C: (por clave, con otra etiqueta), no /tmp');
is($mn{disp_icmp}{c_label}.' | '.$mn{'disk_mibhost-5'}{watch}, 'Disp tda-50 y 10.0.0.150 | s_disk-1', '... el titulo con su nombre y su IP, y el monitor del disco');
# Titles: what is replaced and what is not
my $dv = { name=>'tda-00', domain=>'local', ip=>'10.0.0.1' };
is((CNMControl::Export::label_template('ICMP tda-00.local (10.0.0.1)', $dv))[0], 'ICMP {name}.{domain} ({ip})', 'titulo: nombre completo e IP');
is((CNMControl::Export::label_template('IP 10.0.0.10 y 10.0.0.1', $dv))[0], 'IP 10.0.0.10 y {ip}', '... una IP que empieza igual no se toca');
my ($tt,$tw) = CNMControl::Export::label_template('xtda-00 y tda-00', $dv);
is($tt, 'xtda-00 y {name}', '... el nombre dentro de otra palabra no se toca');
like($tw, qr/lleva 'tda-00' dentro de otra palabra/, '... y avisa');
like((CNMControl::Export::label_template('a {b}', $dv))[1], qr/lleva llaves/, '... con llaves: no se copia');
}

#=== 0026: titles of instances ({instance}) =================================================
{
my $di2 = sub { my (%x)=@_; return { kind=>'metric', device=>'tda-00.local', subtype=>'disk_mibhost', %x }; };
# a) {instance}: one title per instance, its key
my $tt = instbase();
my ($plt,$ct) = splan($tt, {}, $di2->(instances=>{ key=>['/boot','C:'] }, c_label=>'Disco {instance} de tda-00'));
is(scalar(@{$plt->{errors}}), 0, '{instance}: plan sin errores') or diag(join("\n",@{$plt->{errors}}));
is(join(' | ', map { $_->{text} } grep { $_->{op} eq 'c_label' } @{$plt->{actions}}),
	"tda-00.local disk_mibhost '/boot' (iid 2): (vacio) -> \"Disco /boot de tda-00\" | tda-00.local disk_mibhost 'C:' (iid 3): (vacio) -> \"Disco C: de tda-00\"",
	'... un titulo por instancia, con su clave');
is(scalar(@{apply_plan($ct,$plt)}), 0, '... aplicado');
is(join(' | ', map { "$_->{name}=$_->{c_label}" } grep { $_->{name} =~ /^disk_mibhost-[23]$/ } @{$tt->{metrics}}), 'disk_mibhost-2=Disco /boot de tda-00 | disk_mibhost-3=Disco C: de tda-00', '... en sus metricas, recien creadas');
my ($plt2) = splan($tt, {}, $di2->(instances=>{ key=>['/boot','C:'] }, c_label=>'Disco {instance} de tda-00'));
is(scalar(@{$plt2->{actions}}), 0, '... repetido: sin cambios');
# b) a metric that already has a title: the profile does not replace it; -f does
my ($pld) = splan($tt, {}, $di2->(instances=>{ key=>['/boot'] }, c_label=>'Otro {instance}', _label_default=>1));
is(scalar(@{$pld->{actions}}), 0, 'titulo del perfil: no sustituye el que ya tiene la instancia');
my ($plf) = splan($tt, {}, $di2->(instances=>{ key=>['/boot'] }, c_label=>'Otro {instance}'));
is(join(' | ', map { $_->{text} } @{$plf->{actions}}), "tda-00.local disk_mibhost '/boot' (iid 2): \"Disco /boot de tda-00\" -> \"Otro /boot\"", 'titulo explicito: lo cambia');
like(CNMControl::Core::plan_text($plf), qr/MODIFICA: metric\.c_label en 1/, '... y MODIFICA lo cuenta');
my ($pln,$cnu) = splan($tt, {}, $di2->(instances=>{ key=>['/boot'] }, c_label=>undef));
is($pln->{actions}[0]{text}, "tda-00.local disk_mibhost '/boot' (iid 2): \"Disco /boot de tda-00\" -> (vacio)", 'null: quita el titulo');
is(scalar(@{apply_plan($cnu,$pln)}), 0, '... aplicado');
ok(! (grep { $_->{name} eq 'disk_mibhost-2' } @{$tt->{metrics}})[0]{c_label}, '... sin titulo');
# c) a title without {instance}: for one instance, yes; for several, an error
my ($pl1) = splan(instbase(), {}, $di2->(instances=>{ key=>['C:'] }, c_label=>'Disco del sistema'));
is(scalar(@{$pl1->{errors}}).' '.scalar(grep { $_->{op} eq 'c_label' } @{$pl1->{actions}}), '0 1', 'titulo literal para una instancia: vale');
like(join(' ',@{(splan(instbase(), {}, $di2->(instances=>{ all=>1 }, c_label=>'Disco')))[0]{errors}}),
	qr/c_label sin \{instance\} para 3 instancias \('\/', '\/boot', 'C:'\): todas tendrian el mismo titulo/, 'titulo literal para varias: error');
# d) a new device: its titles after its instances
my $tn = instbase(); $tn->{snmp_offers} = { '10.0.0.150'=>[ 'disk_mibhost' ] };
$tn->{device_inst}{13}{disk_mibhost} = { 7=>'USO DE DISCO / (snmp-01.local)', 8=>'USO DE DISCO /var (snmp-01.local)' };
my ($pnn,$cnn) = splan($tn, {}, $nd, { kind=>'metric', device=>'snmp-01.local', subtype=>'disk_mibhost', instances=>{ all=>1 }, c_label=>'Disco {instance} de snmp-01' });
like($pnn->{actions}[-1]{text}, qr/se buscan en el dispositivo tras el alta titulo "Disco \{instance\} de snmp-01"/, 'equipo nuevo: el plan dice el titulo');
is(scalar(@{apply_plan($cnn,$pnn)}), 0, '... aplicado');
is(join(' | ', map { "$_->{name}=$_->{c_label}" } sort { $a->{name} cmp $b->{name} } grep { $_->{id_dev}==13 && $_->{name} =~ /^disk/ } @{$tn->{metrics}}),
	'disk_mibhost-7=Disco / de snmp-01 | disk_mibhost-8=Disco /var de snmp-01', '... cada instancia con su titulo');
my $tn2 = instbase(); $tn2->{snmp_offers} = { '10.0.0.150'=>[ 'disk_mibhost' ] }; $tn2->{device_inst}{13}{disk_mibhost} = { 7=>'USO DE DISCO / (snmp-01.local)', 8=>'USO DE DISCO /var (snmp-01.local)' };
my ($pnn2,$cnn2) = splan($tn2, {}, $nd, { kind=>'metric', device=>'snmp-01.local', subtype=>'disk_mibhost', instances=>{ all=>1 }, c_label=>'Disco' });
like(join(' ',@{apply_plan($cnn2,$pnn2)}), qr/c_label sin \{instance\} para 2 instancias/, '... literal para varias: error en el apply');
# e) the warning of a subtype without rule, once
my $tw = instbase(); $tw->{cfg_snmp}{otro} = [300, 2, '', 'OTRO']; $tw->{assist}{12}{otro}=1;
push @{$tw->{tpl}}, { id_template_metric=>71, id_dev=>12, subtype=>'otro', lapse=>300, id_dest=>12, rows=>[
	{ iid=>'1', label=>'OTRO a (tda-00.local)', status=>'1', watch=>'0', mname=>'otro-1', hiid=>'p' }, { iid=>'2', label=>'OTRO b (tda-00.local)', status=>'1', watch=>'0', mname=>'otro-2', hiid=>'q' } ] };
my ($pw) = splan($tw, {}, { kind=>'metric', device=>'tda-00.local', subtype=>'otro', instances=>{ key=>['a'] } }, { kind=>'metric', device=>'tda-00.local', subtype=>'otro', instances=>{ key=>['b'] } });
is(scalar(grep { /no tiene regla de identidad/ } @{$pw->{warnings}}), 1, 'aviso de subtipo sin regla: una vez por subtipo');
# f) export and profile: the titles of instances, with {instance}
my $tx = xbase();
$tx->{tpl}[1]{rows}[1]{status}='0';
push @{$tx->{metrics}}, { id_metric=>603, id_dev=>12, name=>'disk_mibhost-2', status=>'0', c_label=>'Disco /boot de tda-00', watch=>'0' };
(grep { $_->{name} eq 'disk_mibhost-1' } @{$tx->{metrics}})[0]{c_label} = 'Disco / de tda-00';
my ($cx) = ctx($tx); my ($R) = CNMControl::Instances::rules();
my $sx = (CNMControl::Export::snapshot($cx,'tda-00.local'))[0];
my ($rx) = CNMControl::Export::build($sx, $R, 0);
my $J = JSON->new->canonical(1);
is(join(' | ', map { $J->encode($_) } grep { ($_->{subtype}||'') eq 'disk_mibhost' } @$rx),
	'{"c_label":"Disco {instance} de tda-00","device":"tda-00.local","instances":{"key":["/","/boot"]},"kind":"metric","subtype":"disk_mibhost"} | '
  .'{"c_label":"Disco C de tda-00","device":"tda-00.local","instances":{"key":["C:"]},"kind":"metric","subtype":"disk_mibhost","watch":"s_disk-1"}',
	'export: las que siguen la plantilla, juntas con {instance}; la que no lleva su clave, sola y tal cual');
my ($bx) = validate_state({ version=>1, resources=>$rx });
my $px = make_plan($cx,$bx);
is(scalar(@{$px->{actions}}).'/'.scalar(@{$px->{errors}}), '0/0', '... y aplicado al mismo dispositivo: sin cambios') or diag(join("\n", map { $_->{text} } @{$px->{actions}}), @{$px->{errors}});
# Two instances with the same title that does not carry their key: one resource each
my $ty = xbase(); $ty->{tpl}[1]{rows}[1]{status}='0';
push @{$ty->{metrics}}, { id_metric=>603, id_dev=>12, name=>'disk_mibhost-2', status=>'0', c_label=>'Datos', watch=>'0' };
(grep { $_->{name} eq 'disk_mibhost-1' } @{$ty->{metrics}})[0]{c_label} = 'Datos';
my ($cy) = ctx($ty);
my ($ry) = CNMControl::Export::build((CNMControl::Export::snapshot($cy,'tda-00.local'))[0], $R, 0);
is(join(' | ', map { join(',',@{$_->{instances}{key}}).'='.$_->{c_label} } grep { ($_->{subtype}||'') eq 'disk_mibhost' && ! $_->{watch} } @$ry), '/=Datos | /boot=Datos',
	'export: el mismo titulo literal en dos instancias, un recurso cada una');
my ($by) = validate_state({ version=>1, resources=>$ry });
is(scalar(@{make_plan($cy,$by)->{errors}}), 0, '... y el plan lo acepta');
# Same title template, different monitors: one resource per monitor
my $tv = xbase(); $tv->{tpl}[1]{rows}[1]{status}='0'; $tv->{tpl}[1]{rows}[1]{watch}='s_disk-1';
push @{$tv->{metrics}}, { id_metric=>603, id_dev=>12, name=>'disk_mibhost-2', status=>'0', c_label=>undef, watch=>'s_disk-1' };
my ($cv) = ctx($tv);
my ($rv) = CNMControl::Export::build((CNMControl::Export::snapshot($cv,'tda-00.local'))[0], $R, 0);
is(join(' | ', map { join(',',@{$_->{instances}{key}}).'='.($_->{watch}||'-') } grep { ($_->{subtype}||'') eq 'disk_mibhost' && ! $_->{c_label} } @$rv), '/=- | /boot=s_disk-1',
	'export: sin titulo y con monitores distintos, un recurso por monitor');
my ($rp) = CNMControl::Export::build($sx, $R, 1);
is(join(' | ', map { $_->{c_label} } grep { ($_->{subtype}||'') eq 'disk_mibhost' } @$rp), 'Disco {instance} de {name} | Disco C de {name}', 'perfil: {instance} y {name}');
my $prof = CNMControl::Export::profile($sx, $rp);
my ($pp,$pe) = check_profile($J->decode($J->encode($prof)));
is($pe, undef, '... perfil valido, con {instance} sin declararlo');
my ($rows) = parse_inventory("name;ip\ntda-00;10.0.0.100\n", $pp, {});
my ($rr) = expand($pp,$rows,'origen');
is((grep { ($_->{subtype}||'') eq 'disk_mibhost' } @$rr)[0]{c_label}, 'Disco {instance} de tda-00', '... al expandir, {name} se sustituye y {instance} se queda');
my ($bp) = validate_state({ version=>1, resources=>$rr });
my ($cp) = ctx($tx); my $pp2 = make_plan($cp,$bp);
is(scalar(@{$pp2->{actions}}).'/'.scalar(@{$pp2->{errors}}), '0/0', '... y con el origen como inventario: sin cambios') or diag(join("\n", map { $_->{text} } @{$pp2->{actions}}), @{$pp2->{errors}});
}

#--- 0043: xagent metrics without instances (PROY-CNM-cnm-control-Diseno §3.12) ----------------
{
sub abase { my $t=base();
	$t->{cfg_agent} = {
		custom_nocred => { lapse=>300, cfg=>1, params=>'[-n;IP;;10.0.0.100]', script=>'a.sh' },
		custom_ssh    => { lapse=>300, cfg=>1, params=>'[-n;IP;;10.0.0.100]:[-u;Usuario;;$sec.ssh.user]:[-p;Clave;;$sec.ssh.pwd]', script=>'b.sh' },
		custom_inst   => { lapse=>300, cfg=>2, params=>'', script=>'c.sh' },
		custom_basura => { lapse=>300, cfg=>-1, params=>'', script=>'d.sh' },
		custom_noscr  => { lapse=>300, cfg=>1, params=>'', script=>'e.sh', no_script=>1 },
		custom_noip   => { lapse=>300, cfg=>1, params=>'[-d;Directorio;/tmp;0]', script=>'f.sh', iptab=>0 } };
	push @{$t->{devices}}, { id_dev=>13, name=>'tda-01', domain=>'local', ip=>'10.0.0.1', type=>'' };
	$t->{seq_dev}=13; $t->{creds} = { 12=>['ssh'] };
	return $t; }
sub xres { return { version=>1, resources=>[ map { { kind=>'metric', device=>$_->[0], subtype=>$_->[1], c_label=>"X $_->[1]" } } @_ ] }; }

# a) plan: what is accepted and what is not
my $ta = abase(); my ($ca) = ctx($ta);
my ($ba) = validate_state(xres(['tda-00.local','custom_nocred'],['tda-00.local','custom_ssh'],['tda-01.local','custom_nocred']));
my $pa = make_plan($ca,$ba);
is(scalar(@{$pa->{errors}}), 0, 'xagent cfg=1: plan sin errores (con la credencial que pide, y sin pedir ninguna)') or diag(join("\n",@{$pa->{errors}}));
is(join(' | ', map { "$_->{ref}:$_->{subtype}:$_->{type}" } grep { $_->{op} eq 'provision' } @{$pa->{actions}}),
	'tda-00.local:custom_nocred:xagent | tda-00.local:custom_ssh:xagent | tda-01.local:custom_nocred:xagent', 'xagent: tres provisiones');
is(scalar(@{$pa->{warnings}||[]}), 0, 'xagent: sin avisos del asistente (X1)');
is(scalar(@{$ta->{cred_reads}||[]}), 1, 'credenciales: una consulta, solo de los equipos con subtipos que las piden');
is(scalar(grep { /c\.(user|pwd|port)/ } @{$ta->{cred_reads}||[]}), 0, '... y solo lee el tipo, nunca usuario ni clave');
my @bad = (
	[ ['tda-01.local','custom_ssh'],  qr/no tiene credencial de tipo ssh \(custom_ssh usa \$sec\.ssh\.\*\)/ ],
	[ ['tda-00.local','custom_inst'], qr/xagent con instancias \(cfg=2\): llega despues/ ],
	[ ['tda-00.local','custom_basura'], qr/xagent que no se provisiona \(cfg=-1\)/ ],
	[ ['tda-00.local','custom_noscr'], qr/el script 'e\.sh' del subtipo no existe/ ],
	[ ['tda-00.local','custom_noip'], qr/xagent que no se asocia a dispositivos \(iptab=0\)/ ],
);
foreach my $b (@bad) { my ($bb) = validate_state(xres($b->[0])); my ($cb) = ctx(abase());
	my $pb = make_plan($cb,$bb); like(join(' ', map { ref($_) ? $_->{text} : $_ } @{$pb->{errors}}), $b->[1], "xagent: $b->[1]");
	is(scalar(grep { $_->{op} eq 'provision' } @{$pb->{actions}}), 0, '... y sin provision'); }
# A device created in the same state has no credentials
my ($bn) = validate_state({ version=>1, resources=>[ { kind=>'device', name=>'tda-09', domain=>'local', ip=>'10.0.0.9' },
	{ kind=>'metric', device=>'tda-09.local', subtype=>'custom_ssh' }, { kind=>'metric', device=>'tda-09.local', subtype=>'custom_nocred' } ] });
my ($cn) = ctx(abase()); my $pn = make_plan($cn,$bn);
like(join(' ', map { ref($_) ? $_->{text} : $_ } @{$pn->{errors}}), qr/custom_ssh pide credenciales \(ssh\) y el dispositivo se crea en este estado sin ellas/, 'xagent: equipo nuevo y subtipo con credenciales: error');
unlike(join(' ', map { ref($_) ? $_->{text} : $_ } @{$pn->{errors}}), qr/custom_nocred/, '... el que no pide credenciales, sin error');

# b) apply: mode 1 with the xagent default, then the title
my ($cx,$px) = ctx($ta);
my $e = apply_plan($cx,$pa);
is(scalar(@$e), 0, 'xagent: apply sin errores') or diag(join("\n",@$e));
my @c1 = grep { $_->{init}==1 } @{$px->{calls}};
is(join(' | ', sort map { "$_->{id_dev}=$_->{default}" } @c1), '12=1.300.xagent.custom_nocred,1.300.xagent.custom_ssh | 13=1.300.xagent.custom_nocred', 'apply: modo 1 con 1.<lapse>.xagent.<subtipo>, agrupando por equipo');
ok(! grep({ ! $_->{fast} } @c1), '... con fast');
is(join(',', sort map { "$_->{id_dev}:$_->{name}:".($_->{c_label}//'') } grep { $_->{name} =~ /^custom/ } @{$ta->{metrics}}),
	'12:custom_nocred:X custom_nocred,12:custom_ssh:X custom_ssh,13:custom_nocred:X custom_nocred', 'apply: las tres metricas, con su titulo');
my ($cr) = ctx($ta); my $pr = make_plan($cr, $ba);
is(scalar(@{$pr->{actions}}).'/'.scalar(@{$pr->{errors}}), '0/0', 'xagent: el plan repetido, sin cambios');

# c) apply: the credential was removed between plan and apply
my $tc = abase(); my ($cc,$pc) = ctx($tc);
my ($bc) = validate_state(xres(['tda-00.local','custom_ssh']));
my $plc = make_plan($cc,$bc); is(scalar(@{$plc->{errors}}), 0, 'credencial presente en el plan');
$tc->{creds} = {};
my $ec = apply_plan($cc,$plc);
like(join(' ',@$ec), qr/tda-00\.local custom_ssh: no se crea, el dispositivo no tiene credencial de tipo ssh/, 'apply: la credencial ya no esta: no se crea');
is(scalar(grep { $_->{init}==1 } @{$pc->{calls}}), 0, '... y no se llama al motor');
}

#--- 0045: a base latency metric (cfg=0) is not applied; the configured ones are ------------
{
my $tl = base(); $tl->{cfg_monitor}{mon_tcp} = { lapse=>300, cfg=>0 }; $tl->{cfg_monitor}{'w_mon_tcp-1a2b3c4d'} = { lapse=>300, cfg=>1 };
my ($cl) = ctx($tl);
my ($bl) = validate_state({ version=>1, resources=>[ { kind=>'metric', device=>'tda-00.local', subtype=>'mon_tcp' } ] });
my $pl = make_plan($cl,$bl);
like(join(' ', map { ref($_) ? $_->{text} : $_ } @{$pl->{errors}}), qr/metrica de latencia base sin configurar \(cfg=0\)/, 'latencia: la base (cfg=0), error');
is(scalar(grep { $_->{op} eq 'provision' } @{$pl->{actions}}), 0, '... y sin provision');
($bl) = validate_state({ version=>1, resources=>[ { kind=>'metric', device=>'tda-00.local', subtype=>'w_mon_tcp-1a2b3c4d' } ] });
($cl) = ctx($tl); $pl = make_plan($cl,$bl);
is(scalar(@{$pl->{errors}}), 0, 'latencia: la configurada (cfg=1), sin error') or diag(join("\n", map { ref($_) ? $_->{text} : $_ } @{$pl->{errors}}));
is(join(',', map { "$_->{subtype}:$_->{type}" } grep { $_->{op} eq 'provision' } @{$pl->{actions}}), 'w_mon_tcp-1a2b3c4d:latency', '... y se provisiona');
}

#--- 0050: own metrics, latency configured from a base (PROY-CNM-cnm-control-Diseno §3.15) ---
{
my $id22 = 'w_mon_tcp-'.substr(Digest::MD5::md5_hex('port=22'),1,8);
sub ldbase { my $t=base();
	$t->{cfg_monitor}{mon_tcp}  = { lapse=>300, cfg=>0, params=>'port', items=>'Tiempo', mtype=>'STD_BASE', vlabel=>'s', module=>'mod_tcp', itil_type=>1, top_value=>1, mode=>'GAUGE', severity=>2, apptype=>'IPSERV.TCP', description=>'TCP' };
	$t->{cfg_monitor}{mon_dns}  = { lapse=>300, cfg=>0, params=>'rr|port=53', items=>'Tiempo', severity=>2, apptype=>'IPSERV.DNS', description=>'DNS' };
	$t->{cfg_monitor}{mon_http} = { lapse=>300, cfg=>0, params=>'url|url_type|port|url_params|use_proxy|proxy_user|proxy_pwd|proxy_host|proxy_port|use_realm|realm_user|realm_pwd', severity=>2, description=>'HTTP' };
	$t->{cfg_monitor}{mon_snmp} = { lapse=>300, cfg=>0, params=>'community|version|port' };
	$t->{cfg_monitor}{'w_mon_tcp-'.substr(Digest::MD5::md5_hex('port=22'),1,8)} = { lapse=>300, cfg=>1, custom=>1, subtype=>'mon_tcp', description=>'SSH 22', params=>'port=22', port=>22, severity=>2, apptype=>'IPSERV.TCP' };
	$t->{ltips}{mon_tcp} = 'Conexion TCP';
	push @{$t->{tpl}}, { id_template_metric=>700, id_dev=>12, type=>'latency', subtype=>'mon_tcp', lapse=>300, id_dest=>12, rows=>[ { iid=>'ALL', label=>'SSH 22', status=>'0', watch=>'0', mname=>$id22, hiid=>'h700' } ] };
	return $t; }
my $errs = sub { join(' | ', map { ref($_) ? $_->{text} : $_ } @{$_[0]{errors}}) };
my $def = sub { return { kind=>'metric-def', type=>'latency', from=>'mon_tcp', description=>'TCP 8080 app', params=>{ port=>'8080' }, @_ } };
my $id8080 = 'w_mon_tcp-'.substr(Digest::MD5::md5_hex('port=8080'),1,8);

# a) The point: the metric of one's own and the device that uses it, by its description, in one state (M3)
my $ta = ldbase(); my ($ca,$pa_) = ctx($ta);
my ($ba,$ea) = validate_state({ version=>1, resources=>[ $def->(), { kind=>'metric', device=>'tda-00.local', subtype=>'TCP 8080 app' } ] });
is(scalar(@$ea), 0, 'metrica propia y metrica: estado valido') or diag(join("\n",@$ea));
my $pa = make_plan($ca,$ba);
is($errs->($pa), '', '... plan sin errores');
is(join(' | ', map { "$_->{kind}.$_->{op}" } @{$pa->{actions}}), 'metric-def.create | metric.provision', '... la definicion antes que la metrica');
is($pa->{actions}[0]{text}, "latency mon_tcp 'TCP 8080 app': crear $id8080 (port=8080)", '... crear, con el identificador de la consola, md5 de sus parametros');
is("$pa->{actions}[1]{subtype}:$pa->{actions}[1]{type}", "$id8080:latency", '... y la metrica la nombra por su descripcion');
my ($c2) = ctx($ta); is(JSON->new->canonical(1)->encode(make_plan($c2,$ba)->{actions}), JSON->new->canonical(1)->encode($pa->{actions}), '... el mismo plan otra vez (plan guardado)');
($ca,$pa_) = ctx($ta);
my $e = apply_plan($ca,$pa);
is(scalar(@$e), 0, 'apply sin errores') or diag(join("\n",@$e));
my $row = $ta->{cfg_monitor}{$id8080};
is(join(',', map { "$_=".($row->{$_}//'') } qw(subtype description params port severity apptype items mtype module cfg custom lapse include)),
	'subtype=mon_tcp,description=TCP 8080 app,params=port=8080,port=8080,severity=2,apptype=IPSERV.TCP,items=Tiempo,mtype=STD_BASE,module=mod_tcp,cfg=1,custom=1,lapse=300,include=0',
	'... cfg_monitor como la consola: lo de la base, lapse 300, include 0 (M7)');
is($ta->{ltipsw}{$id8080}{descr}, 'Conexion TCP<br>Configurada con los siguientes parámetros:&nbsp;<strong>port=8080</strong>', '... y su documentacion');
like(join(' ', map { $_->{default} // '' } grep { $_->{init}==1 } @{$pa_->{calls}}), qr/1\.300\.latency\.\Q$id8080\E/, '... y la metrica del dispositivo, provisionada');
my ($cr) = ctx($ta); my $pr = make_plan($cr,$ba);
is(scalar(@{$pr->{actions}}).'/'.scalar(@{$pr->{errors}}), '0/0', '... y el plan repetido: sin cambios') or diag(join("\n", map { $_->{text} } @{$pr->{actions}}), $errs->($pr));

# b) Change the params of one in use (M4): the devices that use it, provisioned again
my ($bb) = validate_state({ version=>1, resources=>[ $def->(description=>'ssh 22', params=>{ port=>'2222' }) ] });
my ($cb,$pb_) = ctx($ta); my $pb = make_plan($cb,$bb);
is(join(' | ', map { $_->{text} } @{$pb->{actions}}), "latency mon_tcp 'ssh 22' ($id22): parametros: port '22' -> '2222' (se vuelven a provisionar sus metricas en 1 dispositivos)",
	'cambiar los parametros: por su descripcion, sin mayusculas; el mismo identificador; con su alcance');
($cb,$pb_) = ctx($ta); is(scalar(@{apply_plan($cb,$pb)}), 0, '... apply sin errores');
is("$ta->{cfg_monitor}{$id22}{params}|$ta->{cfg_monitor}{$id22}{port}|$ta->{cfg_monitor}{$id22}{description}", 'port=2222|2222|SSH 22', '... los parametros y el puerto; la descripcion, como estaba');
is(join(' ', map { "$_->{init}:$_->{id_dev}:".($_->{fast}//'') } @{$pb_->{calls}}), '0:12:1', '... y el dispositivo que la usa, provisionado otra vez (modo 0, fast)');

# c) Another description and the same params: its description changes (M2, C)
my ($bc) = validate_state({ version=>1, resources=>[ $def->(description=>'SSH alternativo', params=>{ port=>'2222' }) ] });
my ($cc) = ctx($ta); my $pc = make_plan($cc,$bc);
is(join(' | ', map { $_->{text} } @{$pc->{actions}}), "latency mon_tcp 'SSH alternativo' ($id22): descripcion 'SSH 22' -> 'SSH alternativo' (tiene los mismos parametros)",
	'otra descripcion y los mismos parametros: se le cambia la descripcion, sin provisionar');
# ... and a metric of the state names it by its new description
($bc) = validate_state({ version=>1, resources=>[ $def->(description=>'SSH alternativo', params=>{ port=>'2222' }), { kind=>'metric', device=>'tda-00.local', subtype=>'SSH alternativo' } ] });
($cc) = ctx($ta); $pc = make_plan($cc,$bc);
is($errs->($pc).'|'.scalar(grep { $_->{kind} eq 'metric' } @{$pc->{actions}}), '|0', '... y una metrica del estado la nombra por su descripcion nueva (la que ya tiene: sin cambios)');
# Its description named by another resource of the state: not taken by its params
($bc) = validate_state({ version=>1, resources=>[ $def->(description=>'Otra', params=>{ port=>'2222' }), $def->(description=>'SSH 22', params=>{ port=>'23' }) ] });
($cc) = ctx($ta); $pc = make_plan($cc,$bc);
is(join(' | ', map { $_->{op} } @{$pc->{actions}}), 'create | update', '... salvo que su descripcion la nombre otro recurso del estado');

# d) Defaults of the base, severity and apptype
my ($bd) = validate_state({ version=>1, resources=>[ { kind=>'metric-def', type=>'latency', from=>'mon_dns', description=>'DNS interno', params=>{ rr=>'www.local' }, severity=>3, apptype=>'X.Y' } ] });
my ($cd) = ctx($ta); my $pd = make_plan($cd,$bd);
is($pd->{actions}[0]{params}.'|'.$pd->{actions}[0]{port}.'|'.$pd->{actions}[0]{severity}.'|'.$pd->{actions}[0]{apptype}, 'rr=www.local|port=53|53|3|X.Y', 'el puerto por defecto de la base; severidad y apptype dados');

# e) What is not accepted
foreach my $x ([ { params=>{ puerto=>'1' } }, qr/parametro 'puerto' desconocido en mon_tcp \(los suyos: port\)/ ],
					[ { from=>'mon_http', params=>{ url=>'http://x', port=>'80', realm_pwd=>'secreto' } }, qr/parametro 'realm_pwd': un secreto; la latencia los guarda como texto/ ],
					[ { from=>'mon_snmp', params=>{ port=>'161' } }, qr/'mon_snmp' no es una metrica base de latencia/ ],
					[ { from=>$id22 }, qr/no es una metrica base de latencia \(cfg=1\)/ ],
					[ { from=>'mon_nada' }, qr/la metrica base 'mon_nada' no existe/ ],
					[ { params=>{} }, qr/falta el puerto/ ],
					[ { params=>{ port=>'80a' } }, qr/params\.port: un numero/ ]) {
	my ($bx,$ex) = validate_state({ version=>1, resources=>[ $def->(%{$x->[0]}) ] });
	my ($cx) = ctx($ta); my $px = make_plan($cx,$bx);
	like($errs->($px), $x->[1], "no se acepta: $x->[1]");
	is(scalar(@{$px->{actions}}), 0, '... y sin acciones');
}
my (undef,$ve) = validate_state({ version=>1, resources=>[ $def->(params=>{ port=>'80|x' }) ] });
like(join(' ',@$ve), qr/params\.port: no puede llevar '\|'/, "un '|' en un valor: rechazado");
# A description of two subtypes: the metric that names it, an error
$ta->{cfg_monitor}{'w_mon_dns-x'} = { lapse=>300, cfg=>1, custom=>1, subtype=>'mon_dns', description=>'TCP 8080 APP', params=>'rr=a|port=53' };
my ($bm) = validate_state({ version=>1, resources=>[ { kind=>'metric', device=>'tda-00.local', subtype=>'TCP 8080 app' } ] });
my ($cm) = ctx($ta);
like($errs->(make_plan($cm,$bm)), qr/la descripcion 'TCP 8080 app' es de 2 subtipos \(w_mon_dns-x, \Q$id8080\E\): usar su identificador/, 'una descripcion de dos subtipos: error en la metrica');
delete $ta->{cfg_monitor}{'w_mon_dns-x'};

# f) The identifier of its params, taken: the next one
my $tf = ldbase(); $tf->{cfg_monitor}{$id8080} = { lapse=>300, cfg=>1, custom=>1, subtype=>'mon_otra', description=>'Otra', params=>'port=1' };
my ($cf) = ctx($tf); my ($bf) = validate_state({ version=>1, resources=>[ $def->() ] });
is(make_plan($cf,$bf)->{actions}[0]{id}, 'w_mon_tcp-'.substr(Digest::MD5::md5_hex("port=8080\0001"),1,8), 'identificador ocupado: el siguiente');

# g) apply: one created with that identifier since the plan; nothing is written
my $tg = ldbase(); my ($cg) = ctx($tg);
my ($bg) = validate_state({ version=>1, resources=>[ $def->(), $def->(description=>'TCP 9090', params=>{ port=>'9090' }) ] });
my $pg = make_plan($cg,$bg);
my $id9090 = 'w_mon_tcp-'.substr(Digest::MD5::md5_hex('port=9090'),1,8);
$tg->{cfg_monitor}{$id9090} = { cfg=>1, custom=>1, subtype=>'mon_tcp', description=>'De otro', params=>'port=1' };
($cg) = ctx($tg); my $eg = apply_plan($cg,$pg);
like(join(' ',@$eg), qr/la metrica \Q$id9090\E ya existe \(creada despues del plan\)/, 'apply: el identificador ya existe: error');
ok(! exists $tg->{cfg_monitor}{$id8080} && ! %{$tg->{ltipsw}||{}}, '... y no se escribe nada (deshecho), tampoco la primera');
}

#--- 0051: own metrics, copies of xagent (PROY-CNM-cnm-control-Diseno §3.15, X4 to X6) -------
{
sub xdbase { my $t=abase();
	$t->{cfg_agent}{xagt_vm}   = { lapse=>300, cfg=>1, script=>'vm.pl', params=>'[-n;IP;;2]:[-P;Port;443;0]', class=>'proxy-linux', apptype=>'VM', items=>'Lat|Err', description=>'VMware rendimiento', custom=>0 };
	$t->{cfg_agent}{xagt_cert} = { lapse=>300, cfg=>1, script=>'cert.pl', params=>'[;IP;;2]', class=>'proxy-linux', apptype=>'SSL', items=>'Dias', description=>'Certificado', custom=>0 };
	$t->{cfg_agent}{xagt_inst} = { lapse=>300, cfg=>2, script=>'vm.pl', params=>'', description=>'Con instancias', custom=>0 };
	$t->{cfg_agent}{xagt_noip} = { lapse=>300, cfg=>1, script=>'noip.pl', params=>'', description=>'Sin IP', custom=>0 };
	$t->{sparams}{'vm.pl'} = [ { hparam=>'h0', position=>0, prefix=>'-n', descr=>'IP', value=>'', param_type=>2 }, { hparam=>'h1', position=>1, prefix=>'-u', descr=>'User', value=>'', param_type=>0 },
										{ hparam=>'h2', position=>2, prefix=>'-p', descr=>'Clave', value=>'', param_type=>1 }, { hparam=>'h3', position=>3, prefix=>'-P', descr=>'Port', value=>'443', param_type=>0 },
										{ hparam=>'h4', position=>4, prefix=>'-v', descr=>'Verboso', value=>'', param_type=>0 } ];
	$t->{sparams}{'cert.pl'} = [ { hparam=>'c0', position=>0, prefix=>'', descr=>'IP', value=>'', param_type=>2 }, { hparam=>'c1', position=>1, prefix=>'', descr=>'Puerto', value=>'443', param_type=>0 } ];
	$t->{sparams}{'noip.pl'} = [ { hparam=>'n0', position=>0, prefix=>'-d', descr=>'Dir', value=>'', param_type=>0 } ];
	$t->{otips}{xagt_vm}=1; $t->{creds} = { 12=>['ssh','vmware'] };
	return $t; }
my $errs = sub { join(' | ', map { ref($_) ? $_->{text} : $_ } @{$_[0]{errors}}) };
my $J = JSON->new->canonical(1);
my $vm = sub { return { kind=>'metric-def', type=>'xagent', from=>'xagt_vm', description=>'vCenter rendimiento',
								params=>{ '-u'=>'$sec.vmware.user', '-p'=>'$sec.vmware.pwd', '-P'=>'8443', '-v'=>JSON::true }, @_ } };
my $p1 = '[-n;IP;;2]:[-u;User;$sec.vmware.user;0]:[-p;Clave;$sec.vmware.pwd;1]:[-P;Port;8443;0]:[-v;Verboso;;0]';
my $id1 = 'custom_'.substr(Digest::MD5::md5_hex("xagt_vm|$p1"),0,8);

# a) The point: the copy, the metric of a device and a monitor of it, all by its description, in one state
my $ta = xdbase(); my ($ca,$pa_) = ctx($ta);
my ($ba,$ea) = validate_state({ version=>1, resources=>[ $vm->(),
	{ kind=>'metric', device=>'tda-00.local', subtype=>'vCenter rendimiento', watch=>'Latencia alta' },
	{ kind=>'monitor', subtype=>'vCenter rendimiento', cause=>'Latencia alta', expr=>{ red=>'v1>100' } } ] });
is(scalar(@$ea), 0, 'copia, metrica y monitor: estado valido') or diag(join("\n",@$ea));
my $pa = make_plan($ca,$ba);
is($errs->($pa), '', '... plan sin errores');
is(join(' | ', map { "$_->{kind}.$_->{op}" } @{$pa->{actions}}), 'metric-def.create | monitor.create | metric.provision | metric.watch', '... la copia, el monitor y la metrica, en ese orden');
is($pa->{actions}[0]{text}, "xagent xagt_vm 'vCenter rendimiento': crear $id1 copiando xagt_vm (-n=IP, -u=\$sec.vmware.user, -p=\$sec.vmware.pwd, -P=8443, -v)", '... crear: los parametros por su prefijo, la IP siempre, -v sin valor');
is($pa->{actions}[1]{subtype}.'|'.$pa->{actions}[2]{subtype}, "$id1|$id1", '... el monitor y la metrica, del subtipo nuevo');
my ($c2) = ctx($ta); is($J->encode(make_plan($c2,$ba)->{actions}), $J->encode($pa->{actions}), '... el mismo plan otra vez');
($ca,$pa_) = ctx($ta);
my $e = apply_plan($ca,$pa);
is(scalar(@$e), 0, 'apply sin errores') or diag(join("\n",@$e));
my $row = $ta->{cfg_agent}{$id1};
is(join(',', map { "$_=".($row->{$_}//'') } qw(description params nparams iptab custom cfg script class apptype items)),
	"description=vCenter rendimiento,params=$p1,nparams=5,iptab=1,custom=1,cfg=1,script=vm.pl,class=proxy-linux,apptype=VM,items=Lat|Err", '... la copia: lo del origen, y su descripcion y parametros');
is(join(' ', map { "$_->{hparam}:$_->{enable}:$_->{value}" } grep { $_->{subtype} eq $id1 } @{$ta->{mparam}}), 'h0:1: h1:1:$sec.vmware.user h2:1:$sec.vmware.pwd h3:1:8443 h4:1:', '... cfg_monitor_param: una fila por parametro del script');
is($ta->{tipdup}{$id1}, 'xagt_vm', '... la documentacion del origen, copiada');
is(unpack('H*', $ta->{atipname}{$id1}), unpack('H*', "Descripci\xc3\xb3n"), '... la suya, con el nombre de la consola: Descripcion con tilde, en UTF-8 (C3B3)');
like($ta->{atips}{$id1}, qr/^Metrica añadida por el usuario utilizando el script <strong>vm\.pl<\/strong> con los parámetros:<br><strong>-n<\/strong> <strong>\(IP\) : SOLAPA_DISPOSITIVOS<\/strong>.*\(Clave\) : \$sec\.vmware\.pwd/, '... y la suya, como la consola');
is(scalar(grep { $_->{mname} eq $id1 } @{$ta->{at}||[]}), 1, '... el monitor, del subtipo nuevo (los del origen no se copian)');
is(join(',', map { "$_->{class}/$_->{apptype}" } grep { $_->{mname} eq $id1 } @{$ta->{at}||[]}), 'proxy-linux/VM', '... con class y apptype de la copia, que aun no existia en el plan');
my ($cr) = ctx($ta); my $pr = make_plan($cr,$ba);
is(scalar(@{$pr->{actions}}).'/'.scalar(@{$pr->{errors}}), '0/0', '... y el plan repetido: sin cambios') or diag(join("\n", map { $_->{text} } @{$pr->{actions}}), $errs->($pr));

# b) Change its params: by its description; the ones not given are not used; workset of its devices
push @{$ta->{metrics}}, { id_metric=>950, id_dev=>12, name=>$id1, status=>'0' } if (! grep { $_->{name} eq $id1 } @{$ta->{metrics}});
my ($bb) = validate_state({ version=>1, resources=>[ $vm->(params=>{ '-u'=>'$sec.vmware.user', '-p'=>'$sec.vmware.pwd', '-P'=>'9443' }) ] });
my ($cb) = ctx($ta); my $pb = make_plan($cb,$bb);
is(join(' | ', map { $_->{text} } @{$pb->{actions}}),
	"xagent xagt_vm 'vCenter rendimiento' ($id1): parametros (-n=IP, -u=\$sec.vmware.user, -p=\$sec.vmware.pwd, -P=8443, -v) -> (-n=IP, -u=\$sec.vmware.user, -p=\$sec.vmware.pwd, -P=9443) (se regeneran los datos de los crawlers de 1 dispositivos)",
	'cambiar los parametros: -P cambia y -v, que no se da, deja de usarse');
@{$ta->{ws}}=(); ($cb) = ctx($ta); is(scalar(@{apply_plan($cb,$pb)}), 0, '... apply sin errores');
is($row->{params}.'|'.$row->{nparams}, '[-n;IP;;2]:[-u;User;$sec.vmware.user;0]:[-p;Clave;$sec.vmware.pwd;1]:[-P;Port;9443;0]|4', '... params y nparams');
is(join(' ', map { "$_->{hparam}:$_->{enable}:$_->{value}" } grep { $_->{subtype} eq $id1 } @{$ta->{mparam}}), 'h0:1: h1:1:$sec.vmware.user h2:1:$sec.vmware.pwd h3:1:9443 h4:0:', '... las filas, cambiadas; ninguna nueva');
like(join(' ',@{$ta->{ws}}), qr/work:12:/, '... y el workset del dispositivo que la usa');

# c) Another description and the same params: its description changes
my ($bc) = validate_state({ version=>1, resources=>[ $vm->(description=>'vCenter 2', params=>{ '-u'=>'$sec.vmware.user', '-p'=>'$sec.vmware.pwd', '-P'=>'9443' }) ] });
my ($cc) = ctx($ta);
is(join(' | ', map { $_->{text} } @{make_plan($cc,$bc)->{actions}}), "xagent xagt_vm 'vCenter 2' ($id1): descripcion 'vCenter rendimiento' -> 'vCenter 2' (tiene los mismos parametros)", 'otra descripcion, los mismos parametros: se le cambia la descripcion');

# d) A script without prefixes: by description
my ($bd) = validate_state({ version=>1, resources=>[ { kind=>'metric-def', type=>'xagent', from=>'xagt_cert', description=>'Cert 8443', params=>{ 'Puerto'=>'8443' } } ] });
my ($cd) = ctx($ta); my $pd = make_plan($cd,$bd);
is($pd->{actions}[0]{params}, '[;IP;;2]:[;Puerto;8443;0]', 'sin prefijo: por su descripcion');

# e) What is not accepted
foreach my $x ([ { params=>{ '-x'=>'1' } }, qr/parametro '-x' desconocido en el script \(los suyos: -n, -u, -p, -P, -v\)/ ],
					[ { params=>{ '-p'=>'secreto' } }, qr/parametro '-p': un secreto; solo una variable \$sec/ ],
					[ { params=>{ '-p'=>'$sec.nada.pwd' } }, qr/parametro '-p': un secreto/ ],
					[ { params=>{ '-n'=>'10.0.0.9' } }, qr/parametro '-n': es la IP del dispositivo y la pone el motor/ ],
					[ { from=>'xagt_inst' }, qr/'xagt_inst' tiene instancias \(cfg=2\)/ ],
					[ { from=>'xagt_noip', params=>{ '-d'=>'/tmp' } }, qr/no tiene ningun parametro que sea la IP del dispositivo/ ],
					[ { from=>'xagt_nada' }, qr/el subtipo xagent 'xagt_nada' no existe/ ]) {
	my ($bx,$ex) = validate_state({ version=>1, resources=>[ $vm->(%{$x->[0]}) ] });
	my ($cx) = ctx($ta); my $px = make_plan($cx,$bx);
	like($errs->($px).join(' ',@$ex), $x->[1], "no se acepta: $x->[1]");
	is(scalar(@{$px->{actions}}), 0, '... y sin acciones');
}
my (undef,$ve) = validate_state({ version=>1, resources=>[ $vm->(params=>{ '-P'=>'1;2' }) ] });
like(join(' ',@$ve), qr/params\.-P: no puede llevar ';', '\[', '\]'/, "un ';' en un valor: rechazado");
(undef,$ve) = validate_state({ version=>1, resources=>[ $vm->(severity=>2) ] });
like(join(' ',@$ve), qr/severity y apptype: solo en latencia/, 'severity en xagent: rechazado');
# The secret written in the database is shown as ****
my $tw = xdbase(); my $pw = '[-n;IP;;2]:[-p;Clave;literal;1]';
$tw->{cfg_agent}{custom_lit} = { %{$tw->{cfg_agent}{xagt_vm}}, custom=>1, description=>'Literal', params=>$pw };
$tw->{mparam} = [ { id_cfg_monitor_param=>1, hparam=>'h0', subtype=>'custom_lit', enable=>1, value=>'' }, { id_cfg_monitor_param=>2, hparam=>'h2', subtype=>'custom_lit', enable=>1, value=>'literal' } ];
my ($bw) = validate_state({ version=>1, resources=>[ $vm->(description=>'Literal', params=>{ '-p'=>'$sec.vmware.pwd' }) ] });
my ($cw) = ctx($tw); my $tx = join(' ', map { $_->{text} } @{make_plan($cw,$bw)->{actions}});
like($tx, qr/parametros \(-n=IP, -p=\*\*\*\*\) -> \(-n=IP, -p=\$sec\.vmware\.pwd\)/, 'un secreto escrito en la base: se muestra ****');
unlike($tx, qr/literal/, '... y nunca su valor');

# f) apply: one created with that identifier since the plan; nothing is written
my $tg = xdbase(); my ($cg) = ctx($tg);
my ($bg) = validate_state({ version=>1, resources=>[ { kind=>'metric-def', type=>'xagent', from=>'xagt_cert', description=>'A', params=>{ Puerto=>'1' } }, { kind=>'metric-def', type=>'xagent', from=>'xagt_cert', description=>'B', params=>{ Puerto=>'2' } } ] });
my $pg = make_plan($cg,$bg);
$tg->{cfg_agent}{$pg->{actions}[1]{id}} = { custom=>0, script=>'otro' };
($cg) = ctx($tg); my $eg = apply_plan($cg,$pg);
like(join(' ',@$eg), qr/ya existe \(creada despues del plan\)/, 'apply: el identificador ya existe: error');
ok(! exists $tg->{cfg_agent}{$pg->{actions}[0]{id}} && ! @{$tg->{mparam}||[]}, '... y no se escribe nada (deshecho), tampoco la primera');
}

#--- 0048: export and new profile copy xagent without instances (cfg=1, iptab=1) ------------
{
my $tg = abase();
$tg->{alert_type}{'s_xa-1'} = 'custom_nocred';
# Active in the template of tda-00: the provisionable one (with title and monitor), and the
# ones that plan rejects; one inactive
my $n=200;
foreach my $x ([custom_nocred=>'0','s_xa-1','X nocred de tda-00 (10.0.0.100)'], [custom_ssh=>'1','0',undef], [custom_inst=>'0','0',undef],
					[custom_basura=>'0','0',undef], [custom_noip=>'0','0',undef]) {
	my ($sub,$st,$w,$cl) = @$x; $n++;
	push @{$tg->{tpl}}, { id_template_metric=>$n, id_dev=>12, type=>'xagent', subtype=>$sub, lapse=>300, id_dest=>12, rows=>[
		{ iid=>'ALL', label=>"$sub (tda-00.local)", status=>$st, watch=>$w, mname=>$sub, hiid=>"h$n" } ] };
	push @{$tg->{metrics}}, { id_metric=>$n, id_dev=>12, name=>$sub, status=>$st, c_label=>$cl, watch=>$w } if ($st eq '0');
}
my ($cg) = ctx($tg); my ($R) = CNMControl::Instances::rules(); my $J = JSON->new->canonical(1);
my $sg = (CNMControl::Export::snapshot($cg,'tda-00.local'))[0];
my ($rg,$wg) = CNMControl::Export::build($sg, $R, 0);
is(join(' | ', map { $J->encode($_) } grep { ($_->{subtype}||'') =~ /^custom/ } @$rg),
	'{"c_label":"X nocred de tda-00 (10.0.0.100)","device":"tda-00.local","kind":"metric","subtype":"custom_nocred","watch":"s_xa-1"}',
	'export xagent: la cfg=1 activa, con su titulo y su monitor; no la inactiva');
my $wgs = join(' | ',@$wg);
like($wgs, qr/custom_inst \(xagent\): no se exporta, tiene instancias \(cfg=2\)/, '... aviso: cfg=2');
like($wgs, qr/custom_basura \(xagent\): no se exporta, no se provisiona \(cfg=-1\)/, '... aviso: cfg=-1');
like($wgs, qr/custom_noip \(xagent\): no se exporta, no se asocia a dispositivos \(iptab=0\)/, '... aviso: iptab=0');
unlike($wgs, qr/custom_nocred|custom_ssh/, '... y ninguno de la exportada ni de la inactiva');
my ($bg,$eg) = validate_state({ version=>1, resources=>$rg });
is(scalar(@$eg), 0, '... es un estado valido') or diag(join("\n",@$eg));
my $pg = make_plan($cg,$bg);
is(scalar(@{$pg->{actions}}).'/'.scalar(@{$pg->{errors}}), '0/0', '... y aplicado al mismo dispositivo: sin cambios') or diag(join("\n", map { $_->{text} } @{$pg->{actions}}), @{$pg->{errors}});
# new profile: the title as a template, and with the origin as inventory, no changes
my ($rq) = CNMControl::Export::build($sg, $R, 1);
is((grep { ($_->{subtype}||'') eq 'custom_nocred' } @$rq)[0]{c_label}, 'X nocred de {name} ({ip})', 'perfil xagent: el titulo con {name} e {ip}');
my ($pq,$pqe) = check_profile($J->decode($J->encode(CNMControl::Export::profile($sg, $rq))));
is($pqe, undef, '... perfil valido');
my ($rows) = parse_inventory("name;ip\ntda-00;10.0.0.100\n", $pq, {});
my ($bq) = validate_state({ version=>1, resources=>(expand($pq,$rows,'origen'))[0] });
my ($cq) = ctx($tg); my $pq2 = make_plan($cq,$bq);
is(scalar(@{$pq2->{actions}}).'/'.scalar(@{$pq2->{errors}}), '0/0', '... y con el origen como inventario: sin cambios') or diag(join("\n", map { $_->{text} } @{$pq2->{actions}}), @{$pq2->{errors}});
# By the catalog, not by the type of the template row
$_->{type}='snmp' foreach (grep { $_->{subtype} =~ /^custom/ } @{$tg->{tpl}});
my ($rs) = CNMControl::Export::build((CNMControl::Export::snapshot((ctx($tg))[0],'tda-00.local'))[0], $R, 0);
is(join(',', map { $_->{subtype} } grep { ($_->{subtype}||'') =~ /^custom/ } @$rs), 'custom_nocred', '... con la fila de la plantilla de otro tipo, lo mismo');
}

#--- 0049: monitors (PROY-CNM-cnm-control-Diseno §3.14, D1 to D8) ---------------------------
{
sub mbase { my $t=abase();
	$t->{cfg_agent}{xagt_prod} = { lapse=>300, cfg=>1, params=>'[-n;IP;;10.0.0.100]', script=>'a.sh' };
	$t->{sinfo} = { custom_nocred=>{ class=>'proxy-linux', apptype=>'app.dns', items=>'Tiempo|Errores', descr=>'DNS check', custom=>1 },
						 xagt_prod=>{ class=>'proxy-linux', apptype=>'app.prod', items=>'Valor', descr=>'Del producto', custom=>0 } };
	return $t; }
my $J = JSON->new->canonical(1);
my $mon = sub { return { kind=>'monitor', subtype=>'custom_nocred', cause=>'DNS lento', expr=>{ red=>'v1>3', orange=>'v1>1' }, @_ } };
my $id0 = 's_custom_nocred-'.substr(Digest::MD5::md5_hex('dns lento'),0,8);
my $errs = sub { join(' | ', map { ref($_) ? $_->{text} : $_ } @{$_[0]{errors}}) };

# a) The point: a new monitor and the metrics that use it, on two devices, in one state (D6)
my $ta = mbase(); my ($ca) = ctx($ta);
my ($ba,$ea) = validate_state({ version=>1, resources=>[ $mon->(),
	{ kind=>'metric', device=>'tda-00.local', subtype=>'custom_nocred', watch=>'DNS lento' },
	{ kind=>'metric', device=>'tda-01.local', subtype=>'custom_nocred', watch=>'dns LENTO ' } ] });
is(scalar(@$ea), 0, 'monitor y metricas: estado valido') or diag(join("\n",@$ea));
my $pa = make_plan($ca,$ba);
is($errs->($pa), '', '... plan sin errores');
is(join(' | ', map { "$_->{kind}.$_->{op}" } @{$pa->{actions}}), 'monitor.create | metric.provision | metric.watch | metric.provision | metric.watch', '... el monitor, antes que las metricas');
is($pa->{actions}[0]{text}, "custom_nocred 'DNS lento': crear $id0 (roja v1>3, naranja v1>1)", '... crear, con el identificador de la causa (D2)');
like($pa->{actions}[2]{text}, qr/watch \(sin monitor\) -> 'DNS lento' \(\Q$id0\E\) \(\+ workset\)$/, '... y la metrica lo usa por su causa, que el plan muestra con el identificador');
my ($cx2) = ctx($ta); my $pa2 = make_plan($cx2,$ba);
is($J->encode($pa2->{actions}), $J->encode($pa->{actions}), '... el mismo plan otra vez: el mismo identificador (plan guardado)');
my ($cap) = ctx($ta);
my $e = apply_plan($cap,$pa);
is(scalar(@$e), 0, 'apply sin errores') or diag(join("\n",@$e));
my ($row) = grep { $_->{monitor} eq $id0 } @{$ta->{at}};
is($J->encode({ map { $_=>$row->{$_} } qw(cause expr severity mname subtype type wsize class apptype) }),
	'{"apptype":"app.dns","cause":"DNS lento","class":"proxy-linux","expr":"v1>3:v1>1:","mname":"custom_nocred","severity":1,"subtype":"custom_nocred","type":"xagent","wsize":0}',
	'... alert_type como la consola: las condiciones por posicion, la severidad mas grave, class y apptype del subtipo (D1, D7)');
like($ta->{tips}{$id0}{descr}, qr/^Monitor para la metrica "DNS check" .*ROJA .*<strong>Tiempo&gt;3<\/strong>/s, '... y su documentacion en tips (D7)');
is(join(',', map { "$_->{id_dev}:".($_->{watch}//'') } grep { $_->{name} eq 'custom_nocred' } @{$ta->{metrics}}), "12:$id0,13:$id0", '... las dos metricas con ese monitor');
my ($cr) = ctx($ta); my $pr = make_plan($cr,$ba);
is(scalar(@{$pr->{actions}}).'/'.scalar(@{$pr->{errors}}), '0/0', '... y el plan repetido: sin cambios') or diag(join("\n", map { $_->{text} } @{$pr->{actions}}), $errs->($pr));

# b) Change the conditions and the window of an existing monitor (D3): its reach
my ($bb) = validate_state({ version=>1, resources=>[ $mon->(expr=>{ red=>'v1>5' }, window=>600) ] });
my ($cb) = ctx($ta); my $pb = make_plan($cb,$bb);
is(join(' | ', map { $_->{text} } @{$pb->{actions}}),
	"custom_nocred 'DNS lento' ($id0): condiciones (roja v1>3, naranja v1>1) -> (roja v1>5); ventana 0 s -> 600 s (afecta a 2 metricas de 2 dispositivos)",
	'modificar: las condiciones y la ventana, con a cuantas metricas afecta');
is(scalar(@{$pb->{warnings}}), 0, '... sin aviso: el subtipo es del usuario');
($cb) = ctx($ta); is(scalar(@{apply_plan($cb,$pb)}), 0, '... apply sin errores');
is("$row->{expr}|$row->{severity}|$row->{wsize}", 'v1>5|1|600', '... la base, cambiada; el identificador, el mismo');
like($ta->{tips}{$id0}{descr}, qr/v1&gt;5/, '... y la documentacion');
($cb) = ctx($ta); is(scalar(@{make_plan($cb,$bb)->{actions}}), 0, '... el plan repetido: sin cambios');
# The same conditions written in another form are not a change
($bb) = validate_state({ version=>1, resources=>[ $mon->(expr=>{ red=>' V1>5 ' }) ] });
($cb) = ctx($ta); is(scalar(@{make_plan($cb,$bb)->{actions}}), 0, '... las mismas condiciones escritas de otra forma: sin cambios');

# c) Change the cause, naming the monitor (D2); a metric uses it by the new cause in the same state
my ($bc) = validate_state({ version=>1, resources=>[ $mon->(cause=>'DNS muy lento', monitor=>$id0, expr=>{ red=>'v1>5' }),
	{ kind=>'metric', device=>'tda-00.local', subtype=>'custom_nocred', watch=>'DNS muy lento' } ] });
my ($cc) = ctx($ta); my $pc = make_plan($cc,$bc);
is(join(' | ', map { $_->{text} } @{$pc->{actions}}), "custom_nocred 'DNS muy lento' ($id0): causa 'DNS lento' -> 'DNS muy lento' (afecta a 2 metricas de 2 dispositivos)",
	'cambiar la causa con "monitor": el mismo identificador; la metrica ya lo tiene');
is($errs->($pc), '', '... sin errores');
($cc) = ctx($ta); apply_plan($cc,$pc); is($row->{cause}, 'DNS muy lento', '... aplicado');

# d) What is not accepted
my @bad = (
	[ { subtype=>'disp_icmp' }, qr/monitores de latencia: no/ ],
	[ { subtype=>'custom_inst' }, qr/xagent con cfg=2: cnm-control solo provisiona cfg=1/ ],
	[ { subtype=>'custom_noip' }, qr/xagent que no se asocia a dispositivos \(iptab=0\)/ ],
	[ { subtype=>'no_existe' }, qr/subtipo 'no_existe' no existe/ ],
	[ { expr=>{ red=>'v3>1' } }, qr/usa v3 y el subtipo da 2 valores \(v1=Tiempo, v2=Errores\)/ ],
	[ { monitor=>'s_nada-00000000' }, qr/el monitor 's_nada-00000000' no existe/ ],
	[ { monitor=>'s_icmp-1' }, qr/el monitor 's_icmp-1' es de la metrica 'disp_icmp', no de 'custom_nocred'/ ],
);
foreach my $x (@bad) {
	my $tb = mbase(); $tb->{alert_type} = { 's_icmp-1'=>'disp_icmp' }; my ($cx) = ctx($tb);
	my ($bx,$ex) = validate_state({ version=>1, resources=>[ $mon->(%{$x->[0]}) ] });
	my $px = make_plan($cx,$bx);
	like($errs->($px), $x->[1], "no se acepta: $x->[1]");
	is(scalar(@{$px->{actions}}), 0, '... y sin acciones');
}
# Two monitors of the subtype with the same cause in the database: which one? (D2)
my $td = mbase(); $td->{at} = [ map { +{ monitor=>"s_custom_nocred-$_", mname=>'custom_nocred', cause=>'DNS lento', expr=>'v1>1', severity=>1, wsize=>0 } } ('a','b') ];
my ($cd) = ctx($td); my ($bd) = validate_state({ version=>1, resources=>[ $mon->(),
	{ kind=>'metric', device=>'tda-00.local', subtype=>'custom_nocred', watch=>'DNS lento' } ] });
my $pd = make_plan($cd,$bd);
like($errs->($pd), qr/2 monitores de custom_nocred con la causa 'DNS lento' \(s_custom_nocred-a, s_custom_nocred-b\): decir cual con "monitor"/, 'dos monitores con la misma causa: error en el monitor');
like($errs->($pd), qr/metric .*2 monitores de custom_nocred con la causa 'DNS lento' .*: usar su identificador/, '... y en la metrica que la nombra');
# A cause that no monitor of the subtype has
($bd) = validate_state({ version=>1, resources=>[ { kind=>'metric', device=>'tda-00.local', subtype=>'custom_nocred', watch=>'DNS lentos' } ] });
($cd) = ctx($td); like($errs->(make_plan($cd,$bd)), qr/el monitor 'DNS lentos' no existe para custom_nocred \(ni como identificador ni como causa; causas de sus monitores: 'DNS lento'\)/,
	'una causa que no existe: error, con las que hay');

# e) The identifier of the cause, taken by another monitor: the next one (D2)
my $te = mbase(); $te->{at} = [ { monitor=>$id0, mname=>'xagt_prod', cause=>'Otra', expr=>'v1>1', severity=>1, wsize=>0 } ];
my ($ce) = ctx($te); my ($be) = validate_state({ version=>1, resources=>[ $mon->() ] });
my $pe = make_plan($ce,$be);
my $id1 = 's_custom_nocred-'.substr(Digest::MD5::md5_hex("dns lento\0001"),0,8);
is($pe->{actions}[0]{id}, $id1, 'identificador ocupado: el siguiente, md5 de la causa y 1');
# Two new monitors of the state whose identifiers would collide: not the same one twice
my ($be2) = validate_state({ version=>1, resources=>[ $mon->(), $mon->(cause=>'DNS LENTO') ] });
is(scalar(@{$be2->{monitor}}), 1, 'la misma causa con otras mayusculas: el mismo monitor (un recurso)');

# f) A monitor of a product subtype (custom=0 is of the metric, not of the monitor; monitors
#    are created by the user, 9-dic-2026): changing it, its cause, or creating one, warns nothing
my $tf = mbase(); $tf->{at} = [ { monitor=>'s_xagt_prod-11111111', mname=>'xagt_prod', cause=>'Alto', expr=>'v1>1', severity=>1, wsize=>0 } ];
my ($cf) = ctx($tf); my ($bf) = validate_state({ version=>1, resources=>[ { kind=>'monitor', subtype=>'xagt_prod', cause=>'Alto', expr=>{ red=>'v1>2' } } ] });
my $pf = make_plan($cf,$bf);
is(join(' ',map { $_->{op} } @{$pf->{actions}}).'|'.join(' ',@{$pf->{warnings}}), 'update|', 'subtipo del producto: se modifica sin aviso');
($cf) = ctx($tf); ($bf) = validate_state({ version=>1, resources=>[ { kind=>'monitor', subtype=>'xagt_prod', cause=>'Muy alto', expr=>{ red=>'v1>1' } } ] });
$pf = make_plan($cf,$bf);
is(join(' ',map { $_->{op} } @{$pf->{actions}}).'|'.join(' ',@{$pf->{warnings}}), 'update|', '... y al cambiarle la causa por sus condiciones, tampoco');
($cf) = ctx($tf); ($bf) = validate_state({ version=>1, resources=>[ { kind=>'monitor', subtype=>'xagt_prod', cause=>'Muy alto', expr=>{ red=>'v1>7' } } ] });
$pf = make_plan($cf,$bf);
is(join(' ',map { $_->{op} } @{$pf->{actions}}).'|'.join(' ',@{$pf->{warnings}}), 'create|', '... y crear uno en un subtipo del producto no avisa: su plugin no lo toca');

# h) Identity C (6-dic-2026): by cause; if no monitor has it, by its conditions
my $th = mbase(); $th->{at} = [ { monitor=>'s_custom_nocred-aaaaaaaa', mname=>'custom_nocred', cause=>'DNS lento', expr=>'v1>3:v2=0 and v1<>2:', severity=>1, wsize=>0 } ];
$th->{metrics} = [ grep { $_->{name} ne 'custom_nocred' } @{$th->{metrics}} ];
push @{$th->{metrics}}, { id_metric=>901, id_dev=>12, name=>'custom_nocred', status=>'0', c_label=>undef, watch=>'s_custom_nocred-aaaaaaaa' };
my $hp = sub { my ($ch) = ctx($th); my ($bh,$eh) = validate_state({ version=>1, resources=>[ @_ ] }); die join("\n",@$eh) if (@$eh); return make_plan($ch,$bh); };
# The same conditions written in another form: the same monitor, and no change
my $ph = $hp->($mon->(cause=>'Resolucion lenta', expr=>{ red=>' V1 > 3.0 ', orange=>'v2==0 && v1!=2' }));
is(join(' | ', map { $_->{text} } @{$ph->{actions}}),
	"custom_nocred 'Resolucion lenta' (s_custom_nocred-aaaaaaaa): causa 'DNS lento' -> 'Resolucion lenta' (tiene las mismas condiciones) (afecta a 1 metricas de 1 dispositivos)",
	'otra causa y las mismas condiciones, escritas de otra forma (=, ==; and, &&; <>, !=; 3.0, 3): se le cambia la causa');
is($errs->($ph), '', '... sin errores');
# ... and a metric of the state uses it by its new cause
$ph = $hp->($mon->(cause=>'Resolucion lenta', expr=>{ red=>'v1>3', orange=>'v2=0 and v1<>2' }),
				{ kind=>'metric', device=>'tda-01.local', subtype=>'custom_nocred', watch=>'Resolucion lenta' });
like(join(' | ', map { $_->{text} } @{$ph->{actions}}), qr/watch \(sin monitor\) -> 'Resolucion lenta' \(s_custom_nocred-aaaaaaaa\)/, '... y una metrica del estado lo usa por la causa nueva');
my ($chx) = ctx($th); my ($bhx) = validate_state({ version=>1, resources=>[ $mon->(cause=>'Resolucion lenta', expr=>{ red=>'v1>3', orange=>'v2=0 and v1<>2' }) ] });
apply_plan($chx, make_plan($chx,$bhx));
is($th->{at}[0]{cause}.'|'.$th->{at}[0]{expr}, 'Resolucion lenta|v1>3:v2=0 and v1<>2:', 'aplicado: la causa nueva; las condiciones, como estaban');
# Other cause and other conditions: a new one
$ph = $hp->($mon->(cause=>'Otra', expr=>{ red=>'v1>4' }));
is(join(' ', map { $_->{op} } @{$ph->{actions}}), 'create', 'otra causa y otras condiciones: uno nuevo');
# The severity counts: the same text in another severity is other conditions
$ph = $hp->($mon->(cause=>'Otra', expr=>{ orange=>'v1>3', red=>'v2=0 and v1<>2' }));
is(join(' ', map { $_->{op} } @{$ph->{actions}}), 'create', '... las mismas condiciones en otras severidades, tambien');
# Its cause named by another resource of the state: not taken by its conditions
$ph = $hp->($mon->(cause=>'Otra', expr=>{ red=>'v1>3', orange=>'v2=0 and v1<>2' }), $mon->(cause=>'Resolucion lenta', expr=>{ red=>'v1>9' }));
is(join(' | ', map { "$_->{op}:".($_->{set} ? join(',',sort keys %{$_->{set}}) : $_->{cause}) } @{$ph->{actions}}), 'create:Otra | update:expr,severity',
	'su causa la nombra otro recurso del estado: ese lo cambia, y el de las mismas condiciones es nuevo');
# Two monitors of the subtype with those conditions and none with the cause: which one?
push @{$th->{at}}, { monitor=>'s_custom_nocred-bbbbbbbb', mname=>'custom_nocred', cause=>'Duplicado', expr=>'v1>3:v2==0 && v1!=2:', severity=>1, wsize=>0 };
$ph = $hp->($mon->(cause=>'Tercera', expr=>{ red=>'v1>3', orange=>'v2=0 and v1<>2' }));
like($errs->($ph), qr/2 monitores de custom_nocred con esas condiciones y ninguno con la causa 'Tercera' \(s_custom_nocred-aaaaaaaa 'Resolucion lenta', s_custom_nocred-bbbbbbbb 'Duplicado'\): decir a cual se le cambia la causa con "monitor"/,
	'dos con esas condiciones y ninguno con la causa: error');
# Two resources of the state, new causes and the same conditions: the first takes it, the second is new
pop @{$th->{at}};
$ph = $hp->($mon->(cause=>'Uno', expr=>{ red=>'v1>3', orange=>'v2=0 and v1<>2' }), $mon->(cause=>'Dos', expr=>{ red=>'v1>3', orange=>'v2=0 and v1<>2' }));
is(join(' | ', map { $_->{op} } @{$ph->{actions}}), 'update | create', 'dos causas nuevas con las mismas condiciones: el primero se queda el monitor y el segundo es nuevo');
is($errs->($ph), '', '... sin errores');

# g) apply: a monitor created with that identifier since the plan is not overwritten; nothing is written
my $tg = mbase(); my ($cg) = ctx($tg);
my ($bg) = validate_state({ version=>1, resources=>[ $mon->(), $mon->(cause=>'Errores', expr=>{ yellow=>'v2>0' }) ] });
my $pg = make_plan($cg,$bg);
# (the second one: the first is already written when it fails)
my $idE = 's_custom_nocred-'.substr(Digest::MD5::md5_hex('errores'),0,8);
is(join(',', map { $_->{id} } @{$pg->{actions}}), "$id0,$idE", 'apply: dos monitores nuevos');
push @{$tg->{at}}, { monitor=>$idE, mname=>'custom_nocred', cause=>'De otro', expr=>'v1>9', severity=>1, wsize=>0 };
($cg) = ctx($tg); my $eg = apply_plan($cg,$pg);
like(join(' ',@$eg), qr/el monitor \Q$idE\E ya existe \(creado despues del plan\)/, '... el segundo identificador ya existe: error');
is(join(',', map { $_->{monitor} } @{$tg->{at}}).' '.scalar(keys %{$tg->{tips}||{}}), "$idE 0", '... y no se escribe nada (deshecho), tampoco el primero');
}

#--- 0046: the assistant warning of latency, only when the assistant can detect the metric --
{
sub lbase { my $t=base();
	$t->{cfg_monitor}{'w_mon_tcp-445'}  = { lapse=>300, cfg=>1, port=>445 };
	$t->{cfg_monitor}{'w_mon_tcp-8080'} = { lapse=>300, cfg=>1, port=>8080 };
	$t->{cfg_monitor}{'w_mon_http-1'}   = { lapse=>300, cfg=>1, port=>80 };
	$t->{assist}{12} = { 'mon_icmp'=>1 };		# computed, without them
	return $t; }
my $tw = lbase(); my ($cw) = ctx($tw);
my ($bw) = validate_state({ version=>1, resources=>[ map { { kind=>'metric', device=>'tda-00.local', subtype=>$_ } } ('w_mon_tcp-445','w_mon_tcp-8080','w_mon_http-1') ] });
my $pw = make_plan($cw,$bw);
my $wt = join(' | ', map { ref($_) ? $_->{text} : $_ } @{$pw->{warnings}||[]});
like($wt, qr/w_mon_tcp-445 no esta en el asistente/, 'aviso: puerto 445, que el asistente mira, si');
unlike($wt, qr/w_mon_tcp-8080/, 'aviso: puerto 8080, fuera de la lista del asistente, no');
unlike($wt, qr/w_mon_http-1/, 'aviso: las de mon_http, que el asistente nunca incluye, no');
is(scalar(@{$pw->{errors}}), 0, '... y sin errores');
is(CNMControl::Kind::Metric::_latency_detectable('disp_icmp',0).CNMControl::Kind::Metric::_latency_detectable('mon_ip_icmp2',0), '11', 'detectable: icmp siempre');
is(CNMControl::Kind::Metric::_latency_detectable('w_mon_ssh-1',22).CNMControl::Kind::Metric::_latency_detectable('w_mon_tcp-1',undef), '10', 'detectable: puerto en la lista si; sin puerto no');
}

# Responses to alerts (0052, PROY-CNM-cnm-control-Diseno §3.16): a new monitor, the metric that
# uses it and the response to its alerts, in one state; the response names the monitor by its
# cause and the device by its name, and takes the instance that the metric leaves in the template
{
	my $mon = sub { return { kind=>'monitor', subtype=>'custom_nocred', cause=>'DNS lento', expr=>{ red=>'v1>3', orange=>'v1>1' }, @_ } };
	my $errs = sub { join(' | ', map { ref($_) ? $_->{text} : $_ } @{$_[0]{errors}}, @{$_[0]{derived}||[]}) };
	my $t = mbase(); $t->{tpl_on_provision}=1; $t->{seq_notif}=40;
	$t->{tr} = [ { id_register_transport=>7, id_notification_type=>1, name=>'NOC' } ];
	my $st = { version=>1, resources=>[ $mon->(cause=>'Correo lento', expr=>{ red=>'v1>9' }),
		{ kind=>'metric', device=>'tda-00.local', subtype=>'custom_nocred', watch=>'Correo lento' },
		{ kind=>'alert-response', name=>'Correo lento - NOC', monitor=>'correo LENTO', transports=>['NOC'], devices=>['tda-00.local'] } ] };
	my ($b,$e) = validate_state($st);
	is(scalar(@$e), 0, 'avisos: estado valido') or diag(join("\n",@$e));
	my ($c) = ctx($t); my $p = make_plan($c,$b);
	is($errs->($p), '', 'avisos: monitor, metrica y aviso en un paso, sin errores');
	is(join(' | ', map { "$_->{kind}.$_->{op}" } @{$p->{actions}}), 'monitor.create | metric.provision | metric.watch | alert-response.create', 'avisos: el aviso, despues de la metrica');
	my $id = 's_custom_nocred-'.substr(Digest::MD5::md5_hex('correo lento'),0,8);
	like($p->{actions}[-1]{text}, qr/crear sobre 'Correo lento' \(\Q$id\E\), severidad roja; transportes NOC; ninguna marca; dispositivos tda-00\.local \(metricas de este estado\)$/, 'avisos: el monitor del mismo estado, por su causa');
	($c) = ctx($t); $e = apply_plan($c,$p);
	is(scalar(@$e), 0, 'avisos: apply sin errores') or diag(join("\n",@$e));
	my ($n) = @{$t->{notif}||[]};
	is(join('|', map { $n->{$_} } qw(id_cfg_notification monitor name severity)), "41|$id|Correo lento - NOC|1", 'avisos: creado sobre el monitor nuevo');
	ok($n->{id_alert_type} >= 1000, 'avisos: id_alert_type del monitor recien creado');
	is(join(',', map { "$_->{nid}:$_->{dev}:$_->{iid}:$_->{mname}" } @{$t->{n2d}||[]}), '41:12:ALL:custom_nocred', 'avisos: el dispositivo, con la instancia que deja la metrica');
	($c) = ctx($t); my $p2 = make_plan($c,$b);
	is(scalar(@{$p2->{actions}}).'/'.$errs->($p2), '0/', 'avisos: el plan otra vez, sin cambios') or diag(join("\n", map { $_->{text} } @{$p2->{actions}}));
	# Without the metric in the state, a device that does not have it is an error
	my ($b3) = validate_state({ version=>1, resources=>[ { kind=>'alert-response', name=>'Otro', monitor=>'Correo lento', transports=>['NOC'], devices=>['tda-01.local'] } ] });
	($c) = ctx($t); my $p3 = make_plan($c,$b3);
	like($errs->($p3), qr/el dispositivo 'tda-01\.local' no tiene ninguna metrica activa con 'Correo lento'/, 'avisos: sin la metrica, error');
	# ... and with it, in the same state, it is not
	my ($b4) = validate_state({ version=>1, resources=>[ { kind=>'metric', device=>'tda-01.local', subtype=>'custom_nocred', watch=>$id },
		{ kind=>'alert-response', id=>41, name=>'Correo lento - NOC', monitor=>$id, devices=>['tda-01.local'] } ] });
	($c) = ctx($t); my $p4 = make_plan($c,$b4);
	is($errs->($p4), '', 'avisos: anadir un dispositivo con su metrica, por id');
	like($p4->{actions}[-1]{text}, qr/^41 'Correo lento - NOC': dispositivos \+ tda-01\.local \(metricas de este estado\)$/, 'avisos: el plan lo dice');
	($c) = ctx($t); $e = apply_plan($c,$p4);
	is(join(',', map { "$_->{dev}" } grep { $_->{nid}==41 } @{$t->{n2d}}), '12,13', 'avisos: anadido');
}
# A latency metric of the same state: the response takes its severity (A4), the one of the state
{
	my $errs = sub { join(' | ', map { ref($_) ? $_->{text} : $_ } @{$_[0]{errors}}, @{$_[0]{derived}||[]}) };
	my $t = ldbase(); $t->{tr} = [ { id_register_transport=>7, id_notification_type=>1, name=>'NOC' } ];
	my ($b) = validate_state({ version=>1, resources=>[ { kind=>'metric-def', type=>'latency', from=>'mon_tcp', description=>'TCP 9090', params=>{ port=>'9090' }, severity=>3 },
		{ kind=>'alert-response', name=>'TCP 9090 caido', monitor=>'tcp 9090', transports=>['NOC'] } ] });
	my ($c) = ctx($t); my $p = make_plan($c,$b);
	is($errs->($p), '', 'avisos: metrica de latencia del mismo estado, por su descripcion');
	like($p->{actions}[-1]{text}, qr/crear sobre 'TCP 9090' \(w_mon_tcp-\w+\), severidad amarilla;/, 'avisos: con la severidad que le da el estado');
	($b) = validate_state({ version=>1, resources=>[ { kind=>'metric-def', type=>'latency', from=>'mon_tcp', description=>'SSH 22', params=>{ port=>'22' }, severity=>3 },
		{ kind=>'alert-response', name=>'SSH caido', monitor=>'SSH 22', transports=>['NOC'] } ] });
	($c) = ctx($t); $p = make_plan($c,$b);
	like($p->{actions}[-1]{text}, qr/crear sobre 'SSH 22' \(w_mon_tcp-\w+\), severidad amarilla;/, 'avisos: la severidad que el estado le cambia a una metrica que ya existe (era naranja)');
}

done_testing();
