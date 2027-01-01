#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the kind "alert-response" (CNMControl::Kind::AlertResponse, PROY-CNM-cnm-control-Diseno
# §3.16): validate, what "monitor" names, plan, apply and plan again, list and export, with an
# in-memory fake database. It does NOT test the SQL against MariaDB: that is measured on a test
# appliance.
#
#   cd /opt/cnm/control && perl t/CTL_alert_response.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use Storable qw(dclone);
use JSON;
use CNMControl::Core qw(validate_state make_plan apply_plan);
use CNMControl::Kind::AlertResponse;
use CNMControl::Audit;
use CNMControl::Limits;
use File::Temp qw(tempdir);

my $AR = 'CNMControl::Kind::AlertResponse';

#--- Fake database ----------------------------------------------------------------
package FakeAR;
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub quote { my ($s,$v)=@_; $v =~ s/'/''/g; return "'$v'"; }
sub _ci { my $s=shift; $s='' if (! defined $s); $s =~ s/^\s+|\s+$//g; return lc $s; }		# the collation: no case, no spaces at the end
sub _n { my ($t,$id)=@_; my ($n)=grep { $_->{id_cfg_notification}==$id } @{$t->{notif}}; return $n; }
sub _tpl { my ($t,$d)=@_; return map { my $tm=$_; map { +{ %$_, id_dev=>$tm->{id_dev}, subtype=>$tm->{subtype}, type=>$tm->{type} } } @{$tm->{rows}} } grep { $_->{id_dev}==$d } @{$t->{tpl}}; }
my $COLS = 'id_cfg_notification,monitor,name,severity,type,type_app,type_run,type_mwatch,wsize,template,title_template';
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my $slice = $attr && $attr->{Slice};
	my @r;
	if    ($q =~ /^SELECT id_cfg_notification,COUNT\(\*\) FROM notifications WHERE id_cfg_notification IN \(([?,]+)\) GROUP BY id_cfg_notification$/) {
		my %i=map{$_=>1}@b; my %n=(); $n{$_->{nid}}++ foreach (grep { $i{$_->{nid}} } @{$t->{sent}||[]}); @r = map { [ $_, $n{$_} ] } sort keys %n; }
	elsif ($q =~ /^SELECT \* FROM (\w+) WHERE id_cfg_notification=\?$/) {
		my $tb=$1;
		if    ($tb eq 'cfg_notifications') { @r = map { +{ %$_ } } grep { $_->{id_cfg_notification}==$b[0] } @{$t->{notif}}; }
		elsif ($tb eq 'cfg_notification2transport') { @r = map { +{ id_cfg_notification=>$_->[0], id_register_transport=>$_->[1] } } grep { $_->[0]==$b[0] } @{$t->{n2t}}; }
		elsif ($tb eq 'cfg_notification2app') { @r = map { +{ id_cfg_notification=>$_->[0], id_monitor_app=>$_->[1] } } grep { $_->[0]==$b[0] } @{$t->{n2a}}; }
		elsif ($tb eq 'cfg_notification2device') { @r = map { +{ id_cfg_notification=>$_->{nid}, id_device=>$_->{dev}, iid=>$_->{iid}, hiid=>$_->{hiid}, mname=>$_->{mname}, status=>$_->{status} } } grep { $_->{nid}==$b[0] } @{$t->{n2d}}; }
		elsif ($tb eq 'notifications') { @r = map { +{ id_cfg_notification=>$_->{nid}, id_notification=>$_->{id}, msg=>$_->{msg} } } grep { $_->{nid}==$b[0] } @{$t->{sent}||[]}; }
		else { die "query not simulated: $q"; }
		return \@r; }
	elsif ($q eq 'SELECT monitor,lapse,cfg,port,description FROM cfg_monitor') { @r = map { [ $_, 300, $t->{cm}{$_}{cfg}, 0, $t->{cm}{$_}{description} ] } sort keys %{$t->{cm}}; }
	elsif ($q eq 'SELECT subtype,lapse,cfg,esp,descr FROM cfg_monitor_snmp') { @r = map { [ $_, 300, 1, '', $t->{snmp}{$_} ] } sort keys %{$t->{snmp}||{}}; }
	elsif ($q =~ /^SELECT a\.subtype,a\.lapse,a\.cfg,a\.params,a\.script,s\.script,a\.iptab,a\.description FROM cfg_monitor_agent a/) { @r = (); }
	elsif ($q eq 'SELECT monitor,cause,mname,expr,severity,hide FROM alert_type') { @r = map { +{ %$_ } } @{$t->{at}}; }
	elsif ($q eq 'SELECT monitor,description,severity,cfg FROM cfg_monitor') { @r = map { +{ monitor=>$_, %{$t->{cm}{$_}} } } sort keys %{$t->{cm}}; }
	elsif ($q =~ /^SELECT \Q$COLS\E FROM cfg_notifications WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; @r = map { +{ %$_ } } grep { $i{$_->{id_cfg_notification}} } @{$t->{notif}}; }
	elsif ($q eq "SELECT $COLS FROM cfg_notifications WHERE monitor=? AND name=?") { @r = map { +{ %$_ } } grep { $_->{monitor} eq $b[0] && _ci($_->{name}) eq _ci($b[1]) } @{$t->{notif}}; }
	elsif ($q eq 'SELECT id_cfg_notification,monitor FROM cfg_notifications WHERE name=? AND monitor<>?') {
		@r = map { +{ id_cfg_notification=>$_->{id_cfg_notification}, monitor=>$_->{monitor} } } grep { _ci($_->{name}) eq _ci($b[0]) && $_->{monitor} ne $b[1] } @{$t->{notif}}; }
	elsif ($q =~ /^SELECT id_cfg_notification,id_register_transport FROM cfg_notification2transport WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; @r = map { [ @$_ ] } grep { $i{$_->[0]} } @{$t->{n2t}}; }
	elsif ($q =~ /^SELECT id_cfg_notification,id_monitor_app FROM cfg_notification2app WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; @r = map { [ @$_ ] } grep { $i{$_->[0]} } @{$t->{n2a}}; }
	elsif ($q =~ /^SELECT id_cfg_notification,id_device,iid,hiid,mname FROM cfg_notification2device WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b;
		@r = map { [ $_->{nid}, $_->{dev}, $_->{iid}, $_->{hiid}, $_->{mname} ] } grep { $i{$_->{nid}} } @{$t->{n2d}}; }
	elsif ($q =~ /^SELECT id_dev,name,domain FROM devices WHERE id_dev IN \(([?,]+)\)$/) { my %i=map{$_=>1}@b;
		@r = map { [ $_->{id_dev}, $_->{name}, $_->{domain} ] } grep { $i{$_->{id_dev}} } @{$t->{devices}}; }
	elsif ($q eq 'SELECT hiid,mname FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=?') {
		@r = map { [ $_->{hiid}, $_->{mname} ] } grep { $_->{nid}==$b[0] && $_->{dev}==$b[1] } @{$t->{n2d}}; }
	elsif ($q eq 'SELECT id_register_transport,id_notification_type,name FROM cfg_register_transports') { @r = map { +{ %$_ } } @{$t->{tr}}; }
	elsif ($q =~ /^SELECT a\.id_monitor_app,a\.name,a\.script,s\.script AS script_ok FROM cfg_monitor_apps a LEFT JOIN cfg_monitor_agent_script s ON s\.script=a\.script WHERE a\.ready=1$/) {
		@r = map { +{ id_monitor_app=>$_->{id}, name=>$_->{name}, script=>$_->{script}, script_ok=>($t->{scripts}{$_->{script}} ? $_->{script} : undef) } } grep { $_->{ready} } @{$t->{apps}}; }
	elsif ($q =~ /^SELECT DISTINCT b\.id_dev,b\.subtype,c\.iid,c\.hiid,c\.mname,c\.label,c\.watch FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE c\.status=0 AND b\.id_dev IN \(([?,]+)\) AND \(c\.watch IN \(([?,]+)\) OR b\.subtype IN \(([?,]+)\)\)$/) {
		my ($nd,$nm)=(($1=~tr/?//),($2=~tr/?//)); my @d=splice(@b,0,$nd); my %m=map{$_=>1} splice(@b,0,$nm);
		foreach my $d (@d) { push @r, map { +{ id_dev=>$d, subtype=>$_->{subtype}, iid=>$_->{iid}, hiid=>$_->{hiid}, mname=>$_->{mname}, label=>$_->{label}, watch=>$_->{watch} } }
			grep { "$_->{status}" eq '0' && ($m{$_->{watch}//''} || $m{$_->{subtype}}) } _tpl($t,$d); } }
	elsif ($q =~ /^SELECT DISTINCT b\.id_dev FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE b\.type='snmp' AND c\.status=0 AND b\.id_dev IN/) {
		my %u=(); foreach my $d (@b) { $u{$d}=1 if (grep { $_->{type} eq 'snmp' && "$_->{status}" eq '0' } _tpl($t,$d)); } @r = map { [$_] } sort keys %u; }
	elsif ($q =~ /^SELECT c\.hiid FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE b\.type='snmp' AND c\.status=0 AND b\.id_dev=\? ORDER BY c\.hiid LIMIT 1$/) {
		my @h = sort map { $_->{hiid} } grep { $_->{type} eq 'snmp' && "$_->{status}" eq '0' } _tpl($t,$b[0]); @r = @h ? ([ $h[0] ]) : (); }
	elsif ($q =~ /^SELECT DISTINCT b\.subtype,c\.iid,c\.hiid,c\.mname,c\.label,c\.watch FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE c\.status=0 AND b\.id_dev=\? AND \(c\.watch=\? OR b\.subtype=\?\) ORDER BY c\.mname$/) {
		@r = map { +{ subtype=>$_->{subtype}, iid=>$_->{iid}, hiid=>$_->{hiid}, mname=>$_->{mname}, label=>$_->{label}, watch=>$_->{watch} } } sort { $a->{mname} cmp $b->{mname} } grep { "$_->{status}" eq '0' && ((($_->{watch}//'') eq $b[1]) || ($_->{subtype} eq $b[2])) } _tpl($t,$b[0]); }
	# listing
	elsif ($q =~ /^SELECT c\.id_cfg_notification,c\.name,c\.monitor,c\.severity,a\.cause,m\.description FROM cfg_notifications c LEFT JOIN alert_type a ON a\.monitor=c\.monitor LEFT JOIN cfg_monitor m ON m\.monitor=c\.monitor( WHERE (.*))? ORDER BY c\.name,c\.id_cfg_notification$/) {
		my $w = $2 || ''; my $like = sub { my ($v,$p)=@_; $p =~ s/^%|%$//g; return defined $v && (index(lc $v, lc $p) >= 0); };
		foreach my $n (sort { $a->{name} cmp $b->{name} || $a->{id_cfg_notification} <=> $b->{id_cfg_notification} } @{$t->{notif}}) {
			my ($at) = grep { $_->{monitor} eq $n->{monitor} } @{$t->{at}}; my $cm = $t->{cm}{$n->{monitor}};
			my @bb = @b; my $ok = 1;
			if ($w =~ /c\.name LIKE \?/) { $ok &&= $like->($n->{name}, shift @bb); }
			if ($w =~ /c\.monitor LIKE \? OR a\.cause LIKE \? OR m\.description LIKE \?/) { my @p = splice(@bb,0,3); $ok &&= ($like->($n->{monitor},$p[0]) || $like->($at && $at->{cause},$p[1]) || $like->($cm && $cm->{description},$p[2])); }
			if ($w =~ /WHERE id_device IN \(([?,]+)\)/) { my $k=($1=~tr/?//); my %d=map{$_=>1} splice(@bb,0,$k); $ok &&= scalar(grep { $_->{nid}==$n->{id_cfg_notification} && $d{$_->{dev}} } @{$t->{n2d}}); }
			if ($w =~ /r\.name LIKE \?/) { my $p = shift @bb; $ok &&= scalar(grep { my $x=$_; $x->[0]==$n->{id_cfg_notification} && grep { $_->{id_register_transport}==$x->[1] && $like->($_->{name},$p) } @{$t->{tr}} } @{$t->{n2t}}); }
			push @r, { id_cfg_notification=>$n->{id_cfg_notification}, name=>$n->{name}, monitor=>$n->{monitor}, severity=>$n->{severity}, cause=>($at ? $at->{cause} : undef), description=>($cm ? $cm->{description} : undef) } if ($ok);
		} }
	elsif ($q =~ /^SELECT t\.id_cfg_notification,r\.name FROM cfg_notification2transport t JOIN cfg_register_transports r ON r\.id_register_transport=t\.id_register_transport WHERE t\.id_cfg_notification IN/) { my %i=map{$_=>1}@b;
		foreach my $x (grep { $i{$_->[0]} } @{$t->{n2t}}) { my ($tr)=grep { $_->{id_register_transport}==$x->[1] } @{$t->{tr}}; push @r, [ $x->[0], $tr->{name} ]; } }
	elsif ($q =~ /^SELECT b\.id_cfg_notification,a\.name FROM cfg_notification2app b JOIN cfg_monitor_apps a ON a\.id_monitor_app=b\.id_monitor_app WHERE b\.id_cfg_notification IN/) { my %i=map{$_=>1}@b;
		foreach my $x (grep { $i{$_->[0]} } @{$t->{n2a}}) { my ($ap)=grep { $_->{id}==$x->[1] } @{$t->{apps}}; push @r, [ $x->[0], $ap->{name} ]; } }
	elsif ($q =~ /^SELECT id_cfg_notification,COUNT\(DISTINCT id_device\) FROM cfg_notification2device WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; my %d=();
		$d{$_->{nid}}{$_->{dev}}=1 foreach (grep { $i{$_->{nid}} } @{$t->{n2d}}); @r = map { [ $_, scalar keys %{$d{$_}} ] } sort keys %d; }
	# export_one
	elsif ($q eq 'SELECT r.name,r.id_notification_type FROM cfg_notification2transport t JOIN cfg_register_transports r ON r.id_register_transport=t.id_register_transport WHERE t.id_cfg_notification=? ORDER BY r.name') {
		foreach my $x (grep { $_->[0]==$b[0] } @{$t->{n2t}}) { my ($tr)=grep { $_->{id_register_transport}==$x->[1] } @{$t->{tr}}; push @r, [ $tr->{name}, $tr->{id_notification_type} ]; } @r = sort { $a->[0] cmp $b->[0] } @r; }
	elsif ($q eq 'SELECT a.id_monitor_app,a.name FROM cfg_notification2app b JOIN cfg_monitor_apps a ON a.id_monitor_app=b.id_monitor_app WHERE b.id_cfg_notification=? ORDER BY a.name') {
		foreach my $x (grep { $_->[0]==$b[0] } @{$t->{n2a}}) { my ($ap)=grep { $_->{id}==$x->[1] } @{$t->{apps}}; push @r, [ $ap->{id}, $ap->{name} ]; } }
	elsif ($q eq 'SELECT id_monitor_app,name FROM cfg_monitor_apps WHERE ready=1') { @r = map { [ $_->{id}, $_->{name} ] } grep { $_->{ready} } @{$t->{apps}}; }
	elsif ($q eq 'SELECT n.id_device,d.name,d.domain,n.iid,n.hiid,n.mname FROM cfg_notification2device n JOIN devices d ON d.id_dev=n.id_device WHERE n.id_cfg_notification=? ORDER BY d.name,d.domain') {
		foreach my $x (grep { $_->{nid}==$b[0] } @{$t->{n2d}}) { my ($d)=grep { $_->{id_dev}==$x->{dev} } @{$t->{devices}}; push @r, [ $x->{dev}, $d->{name}, $d->{domain}, $x->{iid}, $x->{hiid}, $x->{mname} ] if ($d); }
		@r = sort { "$a->[1].$a->[2]" cmp "$b->[1].$b->[2]" } @r; }
	else { die "query not simulated: $q"; }
	return [ map { $slice ? (ref($_) eq 'HASH' ? {%$_} : $_) : $_ } @r ];
}
sub selectcol_arrayref {
my ($s,$q,$attr,$v)=@_; my $t=$s->{t};
	return [ map { $_->{id_dev} } grep { $_->{ip} eq $v } @{$t->{devices}} ] if ($q =~ /WHERE ip=\?/);
	return [ map { $_->{id_dev} } grep { lc("$_->{name}.$_->{domain}") eq $v } @{$t->{devices}} ] if ($q =~ /LOWER\(CONCAT\(name,'\.',domain\)\)=\?/);
	die "query not simulated: $q";
}
sub selectrow_array {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	return ($t->{last_id}) if ($q eq 'SELECT LAST_INSERT_ID()');
	return (($t->{remote}||{})->{$b[0]} ? 1 : 0) if ($q eq 'SELECT COUNT(*) FROM cfg_remote_alerts WHERE id_remote_alert=?');
	if ($q eq 'SELECT id_alert_type FROM alert_type WHERE monitor=?') { my ($a)=grep { $_->{monitor} eq $b[0] } @{$t->{at}}; return $a ? ($a->{id_alert_type}) : (); }
	return (scalar(grep { $_->{monitor} eq $b[0] && _ci($_->{name}) eq _ci($b[1]) } @{$t->{notif}})) if ($q eq 'SELECT COUNT(*) FROM cfg_notifications WHERE monitor=? AND name=?');
	return (_n($t,$b[0]) ? 1 : 0) if ($q eq 'SELECT COUNT(*) FROM cfg_notifications WHERE id_cfg_notification=?');
	return (scalar(grep { $_->{nid}==$b[0] && $_->{dev}==$b[1] } @{$t->{n2d}})) if ($q eq 'SELECT COUNT(*) FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=?');
	if ($q eq 'SELECT status FROM devices WHERE id_dev=?') { my ($d)=grep { $_->{id_dev}==$b[0] } @{$t->{devices}}; return $d ? ($d->{status}) : (); }
	die "query not simulated: $q";
}
sub selectrow_hashref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t};
	if ($q eq "SELECT $COLS FROM cfg_notifications WHERE id_cfg_notification=?") { my $n=_n($t,$b[0]); return $n ? { %$n } : undef; }
	if ($q eq 'SELECT name FROM cfg_notifications WHERE id_cfg_notification=? FOR UPDATE') { my $n=_n($t,$b[0]); return $n ? { name=>$n->{name} } : undef; }
	die "query not simulated: $q";
}
sub do {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	die "simulated failure\n" if ($t->{fail_do} && ($q =~ /$t->{fail_do}/));
	if ($q eq 'INSERT INTO cfg_notifications (monitor,type,type_app,type_run,type_mwatch,name,id_alert_type,severity,wsize,template,title_template) VALUES (?,?,?,?,?,?,?,?,?,?,?)') {
		die "Duplicate entry\n" if (grep { $_->{monitor} eq $b[0] && _ci($_->{name}) eq _ci($b[5]) && $_->{severity}==$b[7] } @{$t->{notif}});
		my %n; @n{qw(monitor type type_app type_run type_mwatch name id_alert_type severity wsize template title_template)} = @b;
		$n{id_cfg_notification} = ++$t->{seq}; $n{id_notification_type}=0; push @{$t->{notif}}, \%n; $t->{last_id}=$t->{seq}; }
	elsif ($q =~ /^UPDATE cfg_notifications SET (.+) WHERE id_cfg_notification=\?$/) { my @c = map { s/=\?//r } split(/,/,$1); my $id=pop @b; my $n=_n($t,$id); die "no row\n" if (! $n); @$n{@c}=@b; }
	elsif ($q eq 'DELETE FROM cfg_notification2transport WHERE id_cfg_notification=?') { $t->{n2t} = [ grep { $_->[0]!=$b[0] } @{$t->{n2t}} ]; }
	elsif ($q eq 'INSERT INTO cfg_notification2transport (id_cfg_notification,id_register_transport) VALUES (?,?)') { push @{$t->{n2t}}, [ @b ]; }
	elsif ($q eq 'DELETE FROM cfg_notification2app WHERE id_cfg_notification=?') { $t->{n2a} = [ grep { $_->[0]!=$b[0] } @{$t->{n2a}} ]; }
	elsif ($q eq 'INSERT INTO cfg_notification2app (id_cfg_notification,id_monitor_app) VALUES (?,?)') { push @{$t->{n2a}}, [ @b ]; }
	elsif ($q eq 'INSERT IGNORE INTO cfg_notification2device (id_cfg_notification,id_device,status,iid,hiid,mname) VALUES (?,?,?,?,?,?)') {
		push @{$t->{n2d}}, { nid=>$b[0], dev=>$b[1], status=>$b[2], iid=>$b[3], hiid=>$b[4], mname=>$b[5] } if (! grep { $_->{nid}==$b[0] && $_->{dev}==$b[1] && $_->{hiid} eq $b[4] && $_->{mname} eq $b[5] } @{$t->{n2d}}); }
	elsif ($q eq 'DELETE FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=?') {
		$t->{n2d} = [ grep { !($_->{nid}==$b[0] && $_->{dev}==$b[1]) } @{$t->{n2d}} ]; }
	elsif ($q eq 'DELETE FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=? AND iid<=>? AND hiid<=>? AND mname<=>?') {
		$t->{n2d} = [ grep { !($_->{nid}==$b[0] && $_->{dev}==$b[1] && ($_->{iid}//'') eq ($b[2]//'') && ($_->{hiid}//'') eq ($b[3]//'') && ($_->{mname}//'') eq ($b[4]//'')) } @{$t->{n2d}} ]; }
	elsif ($q =~ /^DELETE FROM (\w+) WHERE id_cfg_notification=\?$/) {
		my $tb=$1;
		if    ($tb eq 'cfg_notifications') { $t->{notif} = [ grep { $_->{id_cfg_notification}!=$b[0] } @{$t->{notif}} ]; }
		elsif ($tb eq 'cfg_notification2transport') { $t->{n2t} = [ grep { $_->[0]!=$b[0] } @{$t->{n2t}} ]; }
		elsif ($tb eq 'cfg_notification2app') { $t->{n2a} = [ grep { $_->[0]!=$b[0] } @{$t->{n2a}} ]; }
		elsif ($tb eq 'cfg_notification2device') { $t->{n2d} = [ grep { $_->{nid}!=$b[0] } @{$t->{n2d}} ]; }
		elsif ($tb eq 'notifications') { $t->{sent} = [ grep { $_->{nid}!=$b[0] } @{$t->{sent}||[]} ]; }
		else { die "do not simulated: $q"; } }
	else { die "do not simulated: $q"; }
	return 1;
}
sub begin_work { $_[0]{saved}=Storable::dclone($_[0]{t}); }
sub commit     { }
sub rollback   { %{$_[0]{t}} = %{$_[0]{saved}}; }

#--- Test -------------------------------------------------------------------------
package main;

sub base {
	return {
		at => [
			{ id_alert_type=>11, monitor=>'s_cpu-aaaa', cause=>'CPU alta', mname=>'cpu', expr=>'v1>90', severity=>1, hide=>0 },
			{ id_alert_type=>12, monitor=>'s_cpu-bbbb', cause=>'CPU por niveles', mname=>'cpu', expr=>'v1>95:v1>85:', severity=>1, hide=>0 },
			{ id_alert_type=>13, monitor=>'s_if-cccc', cause=>'Trafico alto', mname=>'ifx', expr=>'v1>100', severity=>2, hide=>0 },
			{ id_alert_type=>14, monitor=>'s_disk-dddd', cause=>'Repetida', mname=>'disk', expr=>'v1>1', severity=>2, hide=>0 },
			{ id_alert_type=>15, monitor=>'s_mem-eeee', cause=>'Repetida', mname=>'mem', expr=>'v1>1', severity=>3, hide=>0 },
			{ id_alert_type=>16, monitor=>'s_hid-ffff', cause=>'Oculto', mname=>'hid', expr=>'v1>1', severity=>1, hide=>1 },
			{ id_alert_type=>17, monitor=>'s_dk-gggg', cause=>'Disco > 90', mname=>'disk_mibhost', expr=>'v1>90', severity=>2, hide=>0 },
		],
		cm => {
			'w_mon_tcp-1234' => { description=>'Web 8080', severity=>2, cfg=>1 },
			'mon_icmp'  => { description=>'Disponibilidad ICMP', severity=>1, cfg=>1 },
			'disp_icmp' => { description=>'Disponibilidad', severity=>1, cfg=>1 },
			'mon_snmp'  => { description=>'Monitor de variable snmp', severity=>2, cfg=>1 },
			'mon_xagent'=> { description=>'Monitor xagent', severity=>2, cfg=>0 },
		},
		snmp => { cpu=>'Uso de CPU', ifx=>'Trafico de interfaz', disk=>'Disco', mem=>'Memoria', disk_mibhost=>'Uso de disco' },
		devices => [
			{ id_dev=>1, name=>'srv-web01', domain=>'local', ip=>'10.0.0.1', status=>0 },
			{ id_dev=>2, name=>'srv-web02', domain=>'local', ip=>'10.0.0.2', status=>0 },
			{ id_dev=>3, name=>'srv-db01',  domain=>'local', ip=>'10.0.0.3', status=>1 },
			{ id_dev=>4, name=>'srv-x',     domain=>'local', ip=>'10.0.0.4', status=>0 },
		],
		tpl => [
			{ id_dev=>1, subtype=>'ifx', type=>'snmp', rows=>[ { iid=>'1', hiid=>'h1', mname=>'ifx-1', label=>'Trafico de interfaz eth0 (srv-web01.local)', watch=>'s_if-cccc', status=>0 }, { iid=>'2', hiid=>'h2', mname=>'ifx-2', label=>'Trafico de interfaz eth1 (srv-web01.local)', watch=>'s_if-cccc', status=>0 },
																		 { iid=>'3', hiid=>'h3', mname=>'ifx-3', label=>'Trafico de interfaz eth2 (srv-web01.local)', watch=>'s_if-cccc', status=>1 } ] },
			{ id_dev=>1, subtype=>'cpu', type=>'snmp', rows=>[ { iid=>'ALL', hiid=>'hc1', mname=>'cpu', watch=>'s_cpu-aaaa', status=>0 } ] },
			{ id_dev=>2, subtype=>'cpu', type=>'snmp', rows=>[ { iid=>'ALL', hiid=>'hc2', mname=>'cpu', watch=>'s_cpu-bbbb', status=>0 } ] },
			{ id_dev=>2, subtype=>'w_mon_tcp-1234', type=>'latency', rows=>[ { iid=>'ALL', hiid=>'hw2', mname=>'w_mon_tcp-1234', watch=>'0', status=>0 } ] },
			{ id_dev=>3, subtype=>'cpu', type=>'snmp', rows=>[ { iid=>'ALL', hiid=>'hc3', mname=>'cpu', watch=>'s_cpu-aaaa', status=>0 } ] },
		],
		tr => [ { id_register_transport=>1, id_notification_type=>1, name=>'NOC', value=>'noc@ejemplo.local' },
				  { id_register_transport=>2, id_notification_type=>1, name=>'Guardia', value=>'guardia@ejemplo.local' },
				  { id_register_transport=>3, id_notification_type=>4, name=>'Telegram NOC', value=>'123456' },
				  { id_register_transport=>4, id_notification_type=>1, name=>'Doble', value=>'a@ejemplo.local' },
				  { id_register_transport=>5, id_notification_type=>1, name=>'doble', value=>'b@ejemplo.local' } ],
		apps => [ { id=>21, name=>'Reiniciar', script=>'restart.pl', ready=>1 }, { id=>22, name=>'Ping', script=>'ping.pl', ready=>1 }, { id=>23, name=>'Ping', script=>'ping2.pl', ready=>1 },
					 { id=>24, name=>'Sin script', script=>'nada.pl', ready=>1 }, { id=>25, name=>'No lista', script=>'restart.pl', ready=>0 } ],
		scripts => { 'restart.pl'=>1, 'ping.pl'=>1, 'ping2.pl'=>1 },
		notif => [
			{ id_cfg_notification=>100, monitor=>'s_cpu-aaaa', name=>'CPU alta - NOC', severity=>1, type=>1, type_app=>0, type_run=>0, type_mwatch=>0, wsize=>300, template=>'T1', title_template=>'', id_alert_type=>11 },
			{ id_cfg_notification=>101, monitor=>'s_if-cccc', name=>'Trafico - NOC', severity=>2, type=>0, type_app=>0, type_run=>0, type_mwatch=>0, wsize=>0, template=>'', title_template=>'', id_alert_type=>13 },
			{ id_cfg_notification=>102, monitor=>'', name=>'Huerfano', severity=>1, type=>0, type_app=>0, type_run=>0, type_mwatch=>0, wsize=>0, template=>'', title_template=>'', id_alert_type=>0 },
			{ id_cfg_notification=>103, monitor=>'s_cpu-bbbb', name=>'Niveles', severity=>2, type=>0, type_app=>0, type_run=>0, type_mwatch=>1, wsize=>0, template=>'', title_template=>'', id_alert_type=>12 },
		],
		n2t => [ [100,1], [101,1], [102,1], [103,2] ],
		n2a => [],
		n2d => [ { nid=>100, dev=>3, iid=>'ALL', hiid=>'none', mname=>'', status=>1 }, { nid=>101, dev=>1, iid=>'1', hiid=>'h1', mname=>'ifx-1', status=>0 } ],
		remote => { 77=>1 },
		seq => 200,
	};
}

sub ctx { my $t=shift; return { dbh=>FakeAR->new($t), cid=>'default', cache=>{}, pending=>{}, @_ }; }
# xplan($t, \@resources, %ctx) -> ($plan, $ctx, $by_kind)
sub xplan {
my ($t,$res,%x)=@_;
	my ($bk,$err) = validate_state({ version=>1, resources=>$res });
	die "invalid state: @$err" if (@$err);
	my $c = ctx($t,%x);
	return (make_plan($c,$bk), $c, $bk);
}
# run: plan, apply, and plan again with a new context (as cnm-control apply)
sub run {
my ($t,$res,%x)=@_;
	my ($p,$c,$bk) = xplan($t,$res,%x);
	my $e = apply_plan($c,$p);
	my $c2 = ctx($t,%x);
	my $p2 = make_plan($c2,$bk);
	return ($p,$e,$p2,$c);
}
sub ar { return { kind=>'alert-response', @_ }; }
sub _n_rename { my ($t,$id,$nm)=@_; $_->{name}=$nm foreach (grep { $_->{id_cfg_notification}==$id } @{$t->{notif}}); }
sub errs { my $p=shift; return join("\n", @{$p->{errors}}, @{$p->{derived}||[]}); }
sub warns { my $p=shift; return join("\n", @{$p->{warnings}}); }
sub ntext { my $p=shift; return join("\n", map { $_->{text} } @{$p->{actions}}); }

#--- validate ---------------------------------------------------------------------
{
	my $v = sub { my ($n,$e) = $AR->validate({ kind=>'alert-response', name=>'A', monitor=>'m', @_ }); return $e // ''; };
	is($v->(), '', 'valido: name y monitor');
	like($v->(otra=>1), qr/clave desconocida 'otra'/, 'clave desconocida');
	like(($AR->validate({ kind=>'alert-response', monitor=>'m' }))[1], qr/falta "name"/, 'falta name');
	like(($AR->validate({ kind=>'alert-response', name=>'A' }))[1], qr/falta "monitor"/, 'falta monitor');
	like(($AR->validate({ kind=>'alert-response', name=>'  ', monitor=>'m' }))[1], qr/falta "name"/, 'name en blanco');
	like($v->(id=>0), qr/^id:/, 'id 0');
	like($v->(id=>'12a'), qr/^id:/, 'id no numerico');
	is($v->(id=>12), '', 'id numerico');
	like($v->(severity=>'blue'), qr/severity: red, orange o yellow/, 'severity fuera de red/orange/yellow');
	like($v->(transports=>'NOC'), qr/transports tiene que ser una lista/, 'transports no es lista');
	like($v->(transports=>['NOC','noc']), qr/'noc' repetido/, 'transporte repetido sin distinguir mayusculas');
	like($v->(devices=>['a', '']), qr/elemento vacio/, 'dispositivo vacio');
	like($v->(notify_on_clear=>'si'), qr/notify_on_clear: true o false/, 'marca que no es booleana');
	my ($n) = $AR->validate({ kind=>'alert-response', name=>' A ', monitor=>' m ', notify_on_clear=>JSON::true, app_immediate=>JSON::false, multi_severity_once=>1 });
	is_deeply([ @$n{qw(name monitor notify_on_clear app_immediate multi_severity_once)} ], [ 'A', 'm', 1, 0, 1 ], 'normaliza: recorta y marcas a 0/1');
	like($v->(window=>700000), qr/window: segundos/, 'window demasiado grande');
	like($v->(title_template=>"a\nb"), qr/title_template en una sola linea/, 'title_template con salto de linea');
	is($v->(template=>"Linea 1\nLinea 2\t__DEVICE__"), '', 'template con saltos de linea y tabuladores');
	like($v->(template=>"a\x01"), qr/template con caracteres de control/, 'template con caracteres de control');
	like($v->(name=>'x' x 156), qr/name de mas de 155/, 'name demasiado largo');
	is($AR->key({ id=>5, name=>'A', monitor=>'m' }), 'id:5', 'clave con id');
	is($AR->key({ name=>' Aviso X ', monitor=>' S_Mon ' }), 'new:s_mon|aviso x', 'clave sin id: monitor y nombre sin mayusculas ni espacios');
}

#--- what "monitor" names (A3) ------------------------------------------------------
{
	my $res = sub { my ($r,%x)=@_; my $c=ctx(base(),%x); return CNMControl::Kind::AlertResponse::_resolve($c, { name=>'A', %$r }); };
	my ($m,$e) = $res->({ monitor=>'s_cpu-aaaa' });
	is_deeply([ $m->{id}, $m->{kind}, $m->{sevs} ], [ 's_cpu-aaaa', 'monitor', [1] ], 'monitor por identificador');
	($m,$e) = $res->({ monitor=>'  cpu ALTA ' });
	is($m->{id}, 's_cpu-aaaa', 'monitor por causa, sin mayusculas ni espacios');
	($m,$e) = $res->({ monitor=>'CPU por niveles' });
	is_deeply($m->{sevs}, [1,2], 'monitor de varias severidades: sus severidades');
	($m,$e) = $res->({ monitor=>'Repetida' });
	like($e, qr/2 monitores o metricas responden a 'Repetida' \(s_disk-dddd, s_mem-eeee\): usar su identificador o "subtype"/, 'causa en dos subtipos: error');
	($m,$e) = $res->({ monitor=>'Repetida', subtype=>'mem' });
	is($m->{id}, 's_mem-eeee', 'causa en dos subtipos, con subtype');
	($m,$e) = $res->({ monitor=>'Repetida', subtype=>'Memoria' });
	is($m->{id}, 's_mem-eeee', 'subtype por su descripcion');
	($m,$e) = $res->({ monitor=>'s_hid-ffff' });
	like($e, qr/oculto/, 'monitor oculto (hide=1)');
	($m,$e) = $res->({ monitor=>'Oculto' });
	like($e, qr/no existe/, 'la causa de un monitor oculto no se busca');
	($m,$e) = $res->({ monitor=>'w_mon_tcp-1234' });
	is_deeply([ $m->{id}, $m->{kind}, $m->{sevs} ], [ 'w_mon_tcp-1234', 'latency', [2] ], 'metrica de latencia por identificador, con su severidad');
	($m,$e) = $res->({ monitor=>'web 8080' });
	is($m->{id}, 'w_mon_tcp-1234', 'metrica de latencia por descripcion');
	($m,$e) = $res->({ monitor=>'mon_snmp' });
	is($m->{kind}, 'snmp', 'mon_snmp');
	($m,$e) = $res->({ monitor=>'disp_icmp' });
	is($m->{kind}, 'icmp', 'disp_icmp');
	($m,$e) = $res->({ monitor=>'mon_xagent' });
	like($e, qr/no se puede usar en un aviso/, 'lo que la consola no ofrece de cfg_monitor');
	($m,$e) = $res->({ monitor=>'77' });
	like($e, qr/alerta remota: .*fase siguiente/, 'alerta remota: mas adelante');
	($m,$e) = $res->({ monitor=>'nada de nada' });
	like($e, qr/el monitor 'nada de nada' no existe/, 'no existe');
	# Of this state: a monitor (CNMControl::Kind::Monitor leaves mon_plan) and a latency metric (mdef_plan)
	($m,$e) = $res->({ monitor=>'Disco lleno' }, mon_plan=>{ disk=>{ 'disco lleno'=>{ id=>'s_disk-9999', cause=>'Disco lleno', expr=>{ 1=>'v1>95', 2=>'v1>90' } } } });
	is_deeply([ $m->{id}, $m->{sevs} ], [ 's_disk-9999', [1,2] ], 'monitor del mismo estado por causa, con sus severidades');
	($m,$e) = $res->({ monitor=>'s_disk-9999' }, mon_plan=>{ disk=>{ 'disco lleno'=>{ id=>'s_disk-9999', cause=>'Disco lleno', expr=>{ 3=>'v1>95' } } } });
	is_deeply($m->{sevs}, [3], 'monitor del mismo estado por identificador');
	my $c = ctx(base(), mdef_plan=>{ 'web nueva'=>['w_mon_tcp-5555'] }, mdef_sev=>{ 'w_mon_tcp-5555'=>3 });
	CNMControl::Kind::Metric->catalog($c)->{'w_mon_tcp-5555'} = { type=>'latency', descr=>'Web nueva', planned=>1, cfg=>1 };
	($m,$e) = CNMControl::Kind::AlertResponse::_resolve($c, { name=>'A', monitor=>'Web nueva' });
	is_deeply([ $m->{id}, $m->{kind}, $m->{sevs} ], [ 'w_mon_tcp-5555', 'latency', [3] ], 'metrica de latencia del mismo estado por descripcion, con su severidad');
}

#--- create -------------------------------------------------------------------------
{
	my $t = base();
	my $r = ar(name=>'Trafico - Guardia', monitor=>'Trafico alto', transports=>['Guardia'], devices=>['srv-web01.local'], template=>"Hola __DEVICE__");
	my ($p,$e,$p2,$c) = run($t, [$r]);
	is(errs($p), '', 'crear: sin errores');
	is(scalar @{$p->{actions}}, 1, 'crear: una accion');
	like(ntext($p), qr/'Trafico - Guardia': crear sobre 'Trafico alto' \(s_if-cccc\), severidad naranja; transportes Guardia; ninguna marca; dispositivos srv-web01\.local/, 'crear: el plan lo dice');
	is_deeply($e, [], 'crear: aplica');
	my ($n) = grep { $_->{name} eq 'Trafico - Guardia' } @{$t->{notif}};
	ok($n, 'crear: escrito en cfg_notifications');
	is_deeply([ @$n{qw(monitor severity id_alert_type type type_app type_run type_mwatch wsize template title_template id_notification_type)} ],
				 [ 's_if-cccc', 2, 13, 0, 0, 0, 0, 0, 'Hola __DEVICE__', '', 0 ], 'crear: como la consola (id_alert_type del monitor, marcas sin marcar, ventana 0, id_notification_type 0)');
	is_deeply([ map { $_->[1] } grep { $_->[0]==$n->{id_cfg_notification} } @{$t->{n2t}} ], [2], 'crear: su transporte');
	is_deeply([ map { "$_->{dev}:$_->{iid}:$_->{hiid}:$_->{mname}:$_->{status}" } grep { $_->{nid}==$n->{id_cfg_notification} } @{$t->{n2d}} ],
				 [ '1:1:h1:ifx-1:0', '1:2:h2:ifx-2:0' ], 'crear: una fila por instancia activa con ese monitor (no la inactiva)');
	like(join("\n", @{$c->{apply_warnings}}), qr/creado con el id 201; para cambiarlo despues, poner "id": 201/, 'crear: dice el id');
	is(scalar(grep { /^DELETE/ } @{$c->{dbh}{log}}), 0, 'crear: no borra enlaces (no tiene)');
	is(scalar @{$p2->{actions}}.'|'.errs($p2), '0|', 'crear: aplicar dos veces no cambia nada (el mismo, sin id, no difiere)');
	my $before = scalar @{$t->{notif}};
	my ($p3) = xplan($t, [ { %$r, template=>'Otra' } ]);
	like(errs($p3), qr/ya existe el aviso 201 'Trafico - Guardia' sobre 'Trafico alto' \(s_if-cccc\) y difiere en: template\. Para cambiarlo, poner "id": 201/, 'sin id, ya existe y difiere: error con su id');
	is(scalar @{$t->{notif}}, $before, 'sin id: nunca un segundo aviso');
	my ($p4) = xplan($t, [ { %$r, name=>'  trafico - GUARDIA ' } ]);
	is(scalar @{$p4->{actions}}.'|'.errs($p4), '0|', 'sin id: el nombre se compara como la base de datos (mayusculas, espacios)');
}
{
	my $t = base();
	my ($p) = xplan($t, [ ar(name=>'Niveles 2', monitor=>'CPU por niveles', transports=>['NOC']) ]);
	like(errs($p), qr/tiene varias severidades \(red, orange\): falta "severity"/, 'monitor multiseveridad sin severity: error');
	($p) = xplan($t, [ ar(name=>'Niveles 2', monitor=>'CPU por niveles', severity=>'yellow', transports=>['NOC']) ]);
	like(errs($p), qr/no tiene severidad yellow \(tiene: red, orange\)/, 'severidad que el monitor no tiene');
	($p) = xplan($t, [ ar(name=>'CPU 2', monitor=>'CPU alta', severity=>'orange', transports=>['NOC']) ]);
	like(errs($p), qr/no tiene severidad orange \(tiene: red\)/, 'monitor de una severidad: solo la suya');
	my ($p5,$e5) = run($t, [ ar(name=>'Niveles 2', monitor=>'CPU por niveles', severity=>'orange', transports=>['NOC'], multi_severity_once=>JSON::true, notify_on_clear=>JSON::true, window=>120) ]);
	is(errs($p5), '', 'multiseveridad con severity');
	my ($n) = grep { $_->{name} eq 'Niveles 2' } @{$t->{notif}};
	is_deeply([ @$n{qw(severity type_mwatch type wsize)} ], [ 2, 1, 1, 120 ], 'multiseveridad: severidad 2, marcas y ventana');
	like(warns($p5), qr/sin dispositivos: no avisa de nada/, 'sin dispositivos: aviso');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'CPU alta', multi_severity_once=>JSON::true, app_immediate=>JSON::true, transports=>['NOC']) ]);
	like(warns($p), qr/app_on_clear o app_immediate sin aplicaciones/, 'marca de aplicacion sin aplicaciones: aviso');
	like(warns($p), qr/multi_severity_once en un monitor de una sola severidad/, 'multi_severity_once en monitor de una severidad: aviso');
}
{
	my $t = base();
	my ($p) = xplan($t, [ ar(name=>'X', monitor=>'CPU alta') ]);
	like(errs($p), qr/sin transportes ni aplicaciones: el motor no lo usaria/, 'crear sin transportes ni aplicaciones: error');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'CPU alta', transports=>['Telegram NOC']) ]);
	like(errs($p), qr/'Telegram NOC' no es de correo: solo se admite correo/, 'transporte que no es de correo');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'CPU alta', transports=>['Nadie']) ]);
	like(errs($p), qr/el transporte 'Nadie' no existe \(cnm-control list transports\)/, 'transporte que no existe');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'CPU alta', transports=>['DOBLE']) ]);
	like(errs($p), qr/2 transportes se llaman 'DOBLE'/, 'transporte con nombre repetido');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'CPU alta', transports=>['noc']) ]);
	is(errs($p), '', 'transporte sin distinguir mayusculas');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'CPU alta', apps=>['Ping']) ]);
	like(errs($p), qr/2 aplicaciones se llaman 'Ping' \(22, 23\): usar su numero/, 'aplicacion con nombre repetido');
	my ($p2,$e2) = run($t, [ ar(name=>'X', monitor=>'CPU alta', apps=>['23'], app_on_clear=>JSON::true) ]);
	is(errs($p2), '', 'aplicacion por su numero');
	my ($n) = grep { $_->{name} eq 'X' } @{$t->{notif}};
	is_deeply([ [ map { $_->[1] } grep { $_->[0]==$n->{id_cfg_notification} } @{$t->{n2a}} ], $n->{type_app} ], [ [23], 1 ], 'aplicacion enlazada y app_on_clear');
	($p) = xplan($t, [ ar(name=>'Y', monitor=>'CPU alta', apps=>['Sin script']) ]);
	like(errs($p), qr/no tiene script/, 'aplicacion sin script: el motor no la ejecutaria');
	($p) = xplan($t, [ ar(name=>'Y', monitor=>'CPU alta', apps=>['No lista']) ]);
	like(errs($p), qr/no existe o no esta lista/, 'aplicacion no lista (ready=0)');
}
{
	# Devices (A6)
	my $t = base();
	my ($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['srv-web02.local']) ]);
	like(errs($p), qr/el dispositivo 'srv-web02\.local' no tiene ninguna metrica activa con 'Trafico alto' \(s_if-cccc\) \(ni en este estado\)/, 'dispositivo sin metrica con ese monitor: error');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['no-existe.local']) ]);
	like(errs($p), qr/el dispositivo 'no-existe\.local' no existe ni se crea en este estado/, 'dispositivo que no existe');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['srv-web02.local']) ], met_plan=>{ 'id:2'=>[ { subtype=>'ifx', watch=>'s_if-cccc', change=>1 } ] });
	is(errs($p), '', 'dispositivo con una metrica de este estado con ese monitor');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['srv-web02.local']) ], met_plan=>{ 'id:2'=>[ { subtype=>'ifx', watch=>'s_if-cccc' } ] });
	like(errs($p), qr/no tiene ninguna metrica activa/, 'una metrica de este estado que el plan no cambia no cuenta (ya estaria en la plantilla)');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['srv-web02.local']) ], met_plan=>{ 'id:2'=>[ { subtype=>'ifx', watch=>undef } ] });
	like(errs($p), qr/no tiene ninguna metrica activa/, 'la metrica de este estado sin ese monitor no cuenta');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['nuevo.local']) ], pending=>{ 'nuevo.local'=>1 });
	like(errs($p), qr/'nuevo\.local' no tiene ninguna metrica activa/, 'dispositivo nuevo sin metrica con ese monitor');
	my ($p2,$e2,$p3,$c2) = run($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['nuevo.local']) ], pending=>{ 'nuevo.local'=>1 }, met_plan=>{ 'name:nuevo.local'=>[ { subtype=>'ifx', watch=>'s_if-cccc', change=>1 } ] });
	is(errs($p2), '', 'dispositivo nuevo con una metrica de este estado');
	like(ntext($p2), qr/dispositivos nuevo\.local \(nuevo\)/, 'el plan dice que es nuevo');
	like(join("\n", @{$c2->{apply_warnings}}), qr/'nuevo\.local' no se encuentra despues de crearlo: no se asocia/, 'al aplicar, si no aparece, un aviso (no se escribe nada de el)');
	# mon_snmp: one row 'ALL' per device, with a hiid of its SNMP template
	$t = base();
	my ($p4,$e4) = run($t, [ ar(name=>'S', monitor=>'mon_snmp', transports=>['NOC'], devices=>['10.0.0.1']) ]);
	is(errs($p4), '', 'mon_snmp: dispositivo con SNMP');
	my ($n) = grep { $_->{name} eq 'S' } @{$t->{notif}};
	is_deeply([ map { "$_->{dev}:$_->{iid}:$_->{hiid}:$_->{mname}" } grep { $_->{nid}==$n->{id_cfg_notification} } @{$t->{n2d}} ], [ '1:ALL:h1:mon_snmp' ], 'mon_snmp: una fila ALL, como la consola');
	is($n->{id_alert_type}, 0, 'mon_snmp: id_alert_type 0 (no esta en alert_type)');
	($p) = xplan($t, [ ar(name=>'S2', monitor=>'mon_snmp', transports=>['NOC'], devices=>['srv-x.local']) ]);
	like(errs($p), qr/no tiene ninguna metrica activa SNMP/, 'mon_snmp: dispositivo sin SNMP');
	# latency: by its subtype in the template
	$t = base();
	my ($p5) = run($t, [ ar(name=>'L', monitor=>'Web 8080', transports=>['NOC'], devices=>['srv-web02.local']) ]);
	is(errs($p5), '', 'latencia: el dispositivo tiene la metrica');
	($n) = grep { $_->{name} eq 'L' } @{$t->{notif}};
	is_deeply([ map { "$_->{dev}:$_->{iid}:$_->{mname}" } grep { $_->{nid}==$n->{id_cfg_notification} } @{$t->{n2d}} ], [ '2:ALL:w_mon_tcp-1234' ], 'latencia: su fila');
}
{
	# Names: same name on another monitor (warning); the same response twice in the state
	my $t = base();
	my ($p) = xplan($t, [ ar(name=>'CPU alta - NOC', monitor=>'Trafico alto', transports=>['NOC']) ]);
	like(warns($p), qr/ya hay un aviso 'CPU alta - NOC' sobre otro monitor \(s_cpu-aaaa, id 100\): si querias cambiarle el monitor, poner "id": 100/, 'mismo nombre en otro monitor: aviso con su id');
	($p) = xplan($t, [ ar(name=>'Nuevo', monitor=>'CPU alta', transports=>['NOC']), ar(name=>'nuevo', monitor=>'s_cpu-aaaa', transports=>['Guardia']) ]);
	like(errs($p), qr/el aviso 'nuevo' sobre 'CPU alta' \(s_cpu-aaaa\) ya lo declara otro recurso/, 'el mismo aviso dos veces en el estado (por causa y por identificador)');
}

#--- change by id (A2) ----------------------------------------------------------------
{
	my $t = base();
	my ($p) = xplan($t, [ ar(id=>999, name=>'X', monitor=>'CPU alta') ]);
	like(errs($p), qr/el aviso 999 no existe \(cnm-control list alert-responses\)/, 'id que no existe: error, nunca crea');
	# Monitor and name change: the same row, as the console
	my $n0 = scalar @{$t->{notif}};
	my ($p2,$e2,$p3) = run($t, [ ar(id=>100, name=>'CPU muy alta - NOC', monitor=>'Trafico alto') ]);
	is(errs($p2), '', 'cambiar monitor y nombre con id');
	like(ntext($p2), qr/100 'CPU muy alta - NOC': nombre 'CPU alta - NOC' -> 'CPU muy alta - NOC'; monitor 's_cpu-aaaa' -> 'Trafico alto' \(s_if-cccc\); severidad roja -> naranja/, 'el plan dice que cambia');
	like(warns($p2), qr/cambia el monitor: sus 1 dispositivos asociados se mantienen/, 'cambiar el monitor: los dispositivos se mantienen (aviso)');
	is(scalar @{$t->{notif}}, $n0, 'cambiar monitor y nombre: no crea otro aviso');
	my $n = FakeAR::_n($t,100);
	is_deeply([ @$n{qw(name monitor severity id_alert_type type wsize template)} ], [ 'CPU muy alta - NOC', 's_if-cccc', 2, 13, 1, 300, 'T1' ],
				 'cambiar: id_alert_type del monitor nuevo; lo no dado no se toca (marca, ventana, plantilla)');
	is(scalar @{$p3->{actions}}.'|'.errs($p3), '0|', 'cambiar: el plan otra vez, vacio');
	is_deeply([ map { "$_->{dev}:$_->{iid}" } grep { $_->{nid}==100 } @{$t->{n2d}} ], [ '3:ALL' ], 'cambiar el monitor no toca los dispositivos');
}
{
	my $t = base();
	my ($p) = xplan($t, [ ar(id=>100, name=>'Trafico - NOC', monitor=>'Trafico alto') ]);
	like(errs($p), qr/ya hay otro aviso 'Trafico - NOC' sobre 'Trafico alto' \(s_if-cccc\) \(101\)/, 'con id, el nombre y monitor de otro: error');
	($p) = xplan($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'CPU por niveles') ]);
	is(errs($p), '', 'a multiseveridad, la severidad del aviso (roja) es una de las suyas: se mantiene');
	($p) = xplan($t, [ ar(id=>101, name=>'Trafico - NOC', monitor=>'CPU por niveles') ]);
	is(errs($p), '', 'a multiseveridad: la severidad del aviso (naranja) es una de las suyas: se mantiene');
}
{
	my $t = base();
	$t->{notif}[1]{severity} = 3;
	my ($p) = xplan($t, [ ar(id=>101, name=>'Trafico - NOC', monitor=>'CPU por niveles') ]);
	like(errs($p), qr/varias severidades \(red, orange\) y la del aviso \(amarilla\) no es una de ellas: falta "severity"/, 'a multiseveridad sin su severidad: error');
	($p) = xplan($t, [ ar(id=>101, name=>'Trafico - NOC', monitor=>'CPU por niveles', severity=>'red') ]);
	is(errs($p), '', 'a multiseveridad con severity');
}
{
	# Transports: the whole set; devices: added; flags given
	my $t = base();
	my ($p,$e,$p2) = run($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'s_cpu-aaaa', transports=>['Guardia','NOC'], devices=>['srv-db01.local','srv-web01.local'], notify_on_clear=>JSON::false) ]);
	is(errs($p), '', 'cambiar transportes, dispositivos y una marca');
	like(ntext($p), qr/aviso al borrarse no; transportes NOC -> NOC, Guardia; dispositivos \+ srv-web01\.local \(1 ya completos\)/, 'el plan: transportes, dispositivos (uno ya asociado, con fila ALL) y marca');
	is_deeply([ sort map { $_->[1] } grep { $_->[0]==100 } @{$t->{n2t}} ], [1,2], 'transportes: el conjunto entero');
	is_deeply([ sort map { "$_->{dev}:$_->{iid}" } grep { $_->{nid}==100 } @{$t->{n2d}} ], [ '1:ALL', '3:ALL' ], 'dispositivos: anadido srv-web01 (su instancia de cpu); el que tenia ALL, intacto');
	is(FakeAR::_n($t,100)->{type}, 0, 'marca cambiada');
	is(scalar @{$p2->{actions}}.'|'.errs($p2), '0|', 'el plan otra vez, vacio');
	my ($p3,$e3) = run($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'s_cpu-aaaa', transports=>['Guardia']) ]);
	is_deeply([ map { $_->[1] } grep { $_->[0]==100 } @{$t->{n2t}} ], [2], 'transportes: quitar uno (la lista es el conjunto entero)');
	is_deeply([ sort map { "$_->{dev}" } grep { $_->{nid}==100 } @{$t->{n2d}} ], [ 1, 3 ], 'dispositivos: no se quitan aunque no esten en el estado');
	my ($p4) = xplan($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'s_cpu-aaaa', transports=>[]) ]);
	like(errs($p4), qr/se quedaria sin transportes ni aplicaciones/, 'quitar todos los transportes sin aplicaciones: error');
	my ($p5) = xplan($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'s_cpu-aaaa') ]);
	is(scalar @{$p5->{actions}}.'|'.errs($p5), '0|', 'sin transports: no se tocan');
}
{
	# apply: since the plan, the response was deleted, or a new one with that name was created
	my $t = base();
	my ($p,$c) = xplan($t, [ ar(name=>'Z', monitor=>'CPU alta', transports=>['NOC']), ar(id=>100, name=>'Otro nombre', monitor=>'s_cpu-aaaa', transports=>['Guardia']) ]);
	is_deeply([ map { $_->{op} } @{$p->{actions}} ], [ 'create', 'update' ], 'primero se crea, despues se cambia');
	$t->{notif} = [ grep { $_->{id_cfg_notification} != 100 } @{$t->{notif}} ];
	my $n0 = scalar @{$t->{notif}}; my $t0 = scalar @{$t->{n2t}};
	my $e = apply_plan($c,$p);
	like(join("\n",@$e), qr/avisos \(deshecho\): .*el aviso 100 ya no existe/, 'aviso borrado despues del plan: error');
	is(scalar(@{$t->{notif}}).'|'.scalar(@{$t->{n2t}}), "$n0|$t0", 'deshecho: no se ha escrito nada (tampoco el nuevo)');
	is_deeply($c->{apply_warnings} || [], [], 'deshecho: no dice que se ha creado el nuevo');
	# A device that someone associated since the plan is not touched
	$t = base();
	push @{$t->{n2d}}, { nid=>100, dev=>1, iid=>'ALL', hiid=>'none', mname=>'', status=>0 };
	($p,$c) = xplan($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'s_cpu-aaaa', devices=>['srv-web01.local']) ]);
	is(scalar @{$p->{actions}}, 0, 'dispositivo ya asociado: sin cambios');
	$t->{n2d} = [ grep { !($_->{nid}==100 && $_->{dev}==1) } @{$t->{n2d}} ];
	($p,$c) = xplan($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'s_cpu-aaaa', devices=>['srv-web01.local']) ]);
	push @{$t->{n2d}}, { nid=>100, dev=>1, iid=>'ALL', hiid=>'none', mname=>'', status=>0 };
	$e = apply_plan($c,$p);
	is_deeply([ $e, [ sort map { "$_->{dev}:$_->{iid}" } grep { $_->{nid}==100 } @{$t->{n2d}} ] ], [ [], [ '1:ALL', '3:ALL' ] ], 'asociado por otro despues del plan: no se le anaden filas');
	$t = base();
	($p,$c) = xplan($t, [ ar(name=>'Z', monitor=>'CPU alta', transports=>['NOC']) ]);
	push @{$t->{notif}}, { id_cfg_notification=>150, monitor=>'s_cpu-aaaa', name=>'z', severity=>1 };
	$e = apply_plan($c,$p);
	like(join("\n",@$e), qr/ya hay un aviso con ese nombre sobre s_cpu-aaaa \(creado despues del plan\)/, 'creado por otro despues del plan: error');
	$t = base(); $t->{fail_do} = 'INSERT IGNORE INTO cfg_notification2device';
	($p,$c) = xplan($t, [ ar(name=>'Z', monitor=>'CPU alta', transports=>['NOC'], devices=>['srv-web01.local']) ]);
	$n0 = scalar @{$t->{notif}};
	$e = apply_plan($c,$p);
	is(scalar(@{$t->{notif}}).'|'.(scalar(@$e) ? 'error' : 'ok'), "$n0|error", 'fallo al escribir los dispositivos: deshecho entero');
	is_deeply($c->{apply_warnings} || [], [], 'deshecho: no dice que se ha creado');
}

#--- instances (A6, 8-dic-2026: the unit is the row of the console) --------------------
sub disks {
	my $t = base();
	my $dk = sub { my ($dev,$iid,$txt,$st)=@_; return { iid=>$iid, hiid=>"hd$dev-$iid", mname=>"disk_mibhost-$iid", label=>"Uso de disco $txt (srv)", watch=>'s_dk-gggg', status=>($st // 0) }; };
	push @{$t->{tpl}}, { id_dev=>1, subtype=>'disk_mibhost', type=>'snmp', rows=>[ $dk->(1,'1','C:\ Label:OS'), $dk->(1,'2','E:\ Label:Datos'), $dk->(1,'3','F:\ Label:Logs'), $dk->(1,'4','G:\ Label:Viejo',1) ] };
	push @{$t->{tpl}}, { id_dev=>2, subtype=>'disk_mibhost', type=>'snmp', rows=>[ $dk->(2,'1','/'), $dk->(2,'2','/boot') ] };
	push @{$t->{tpl}}, { id_dev=>4, subtype=>'disk_mibhost', type=>'snmp', rows=>[ $dk->(4,'1','C:\ Label:A'), $dk->(4,'2','C:\ Label:B'), $dk->(4,'3','D:\ Label:X') ] };
	push @{$t->{notif}}, { id_cfg_notification=>110, monitor=>'s_dk-gggg', name=>'Disco - NOC', severity=>2, type=>1, type_app=>0, type_run=>0, type_mwatch=>0, wsize=>0, template=>'', title_template=>'', id_alert_type=>17 };
	push @{$t->{n2t}}, [ 110, 1 ];
	push @{$t->{n2d}}, { nid=>110, dev=>1, iid=>'1', hiid=>'hd1-1', mname=>'disk_mibhost-1', status=>0 };
	return $t;
}
sub rows110 { my ($t,$dev)=@_; return [ sort map { $_->{mname} } grep { $_->{nid}==110 && $_->{dev}==$dev } @{$t->{n2d}} ]; }
sub d110 { return ar(id=>110, name=>'Disco - NOC', monitor=>'Disco > 90', devices=>[ @_ ]); }
{
	my $v = sub { my ($n,$e) = $AR->validate({ kind=>'alert-response', name=>'A', monitor=>'m', @_ }); return ($n,$e // ''); };
	my ($n,$e) = $v->(devices=>[ 'a.local', { device=>' b.local ', instances=>{ key=>['C:'] } } ]);
	is($e, '', 'devices: texto y objeto con instances');
	is_deeply([ $n->{devices}, $n->{_dsel} ], [ [ 'a.local', 'b.local' ], { 'b.local'=>{ key=>['C:'] } } ], 'devices: normaliza el nombre y guarda el selector');
	(undef,$e) = $v->(devices=>[ { device=>'b.local' } ]);
	like($e, qr/falta "instances" en 'b\.local'/, 'devices: objeto sin instances');
	(undef,$e) = $v->(devices=>[ { device=>'b.local', instances=>{ key=>['C:'] }, otra=>1 } ]);
	like($e, qr/clave desconocida 'otra'/, 'devices: clave desconocida en el objeto');
	(undef,$e) = $v->(devices=>[ { instances=>{ key=>['C:'] } } ]);
	like($e, qr/falta "device"/, 'devices: objeto sin device');
	(undef,$e) = $v->(devices=>[ { device=>'b.local', instances=>{ key=>'C:' } } ]);
	like($e, qr/devices 'b\.local': instances\.key tiene que ser una lista/, 'devices: selector mal escrito (el mismo texto que metric)');
	(undef,$e) = $v->(devices=>[ 'b.local', { device=>'B.local', instances=>{ key=>['C:'] } } ]);
	like($e, qr/'B\.local' repetido/, 'devices: el mismo dispositivo dos veces');
	($n) = $v->(devices=>[ { device=>'b.local', instances=>{ all=>JSON::true } } ]);
	ok(! $n->{_dsel}, 'devices: {"all": true} es el dispositivo');
	(undef,$e) = $v->(devices=>[ ['x'] ]);
	like($e, qr/cada elemento es un texto o \{"device"/, 'devices: elemento que no es texto ni objeto');
}
{
	# The device: the rows it lacks are added, also when it already has one (A6, 8-dic-2026)
	my $t = disks();
	my ($p,$e,$p2,$c) = run($t, [ d110('srv-web01.local') ]);
	is(errs($p), '', 'completar: sin errores');
	like(ntext($p), qr/^110 'Disco - NOC': dispositivos \+ srv-web01\.local \(\+ E:, F:; ya tenia 1\)$/, 'completar: el plan dice las instancias que faltan');
	is_deeply($e, [], 'completar: aplica');
	is_deeply(rows110($t,1), [ 'disk_mibhost-1', 'disk_mibhost-2', 'disk_mibhost-3' ], 'completar: C:, E: y F:, no la inactiva G:');
	is(scalar @{$p2->{actions}}.'|'.errs($p2), '0|', 'completar: aplicar dos veces no cambia nada');
	my ($f) = grep { $_->{nid}==110 && $_->{mname} eq 'disk_mibhost-2' } @{$t->{n2d}};
	is("$f->{iid}|$f->{hiid}|$f->{status}", '2|hd1-2|0', 'completar: la fila como la consola (iid, hiid, estado del dispositivo)');
}
{
	my $t = disks();
	my ($p) = xplan($t, [ d110({ device=>'srv-web01.local', instances=>{ key=>['C:'] } }) ]);
	is(scalar @{$p->{actions}}.'|'.errs($p).'|'.warns($p), '0||', 'selector: solo C:, que ya esta: sin cambios ni avisos');
	my ($p1,$e1,$p12) = run($t, [ d110({ device=>'srv-web01.local', instances=>{ key=>['C:','E:'] } }) ]);
	like(ntext($p1), qr/dispositivos \+ srv-web01\.local \(\+ E:; ya tenia 1\)$/, 'selector: anade E:');
	is_deeply(rows110($t,1), [ 'disk_mibhost-1', 'disk_mibhost-2' ], 'selector: escribe solo E: (no F:)');
	is(scalar @{$p12->{actions}}, 0, 'selector: aplicar dos veces no cambia nada');
	($p) = xplan($t, [ d110({ device=>'srv-web01.local', instances=>{ key=>['C:'] } }) ]);
	is(scalar @{$p->{actions}}.'|'.errs($p), '0|', 'el estado pide menos de lo que hay: no se quita nada (A8)');
	like(warns($p), qr/'srv-web01\.local': E: esta en el aviso y el estado no lo pide: no se quita \(sin borrados\)/, 'el estado pide menos de lo que hay: aviso');
	($p) = xplan($t, [ d110({ device=>'srv-web01.local', instances=>{ label_like=>'disco F:' } }) ]);
	like(ntext($p), qr/\+ F:; ya tenia 2/, 'label_like: elige por la etiqueta');
	($p) = xplan($t, [ d110({ device=>'srv-web01.local', instances=>{ iid=>['3'] } }) ]);
	like(ntext($p), qr/\+ F:; ya tenia 2/, 'iid: elige por el iid');
}
{
	my $t = disks();
	my ($p) = xplan($t, [ d110({ device=>'srv-web01.local', instances=>{ key=>['G:'] } }) ]);
	like(errs($p), qr/'srv-web01\.local': la clave 'G:' no corresponde a ninguna instancia del dispositivo con el monitor \(hay: 'C:', 'E:', 'F:'\)/, 'una clave que no esta (G: inactiva): error, con las que hay');
	is(scalar @{$p->{actions}}, 0, 'una clave que no esta: nada');
	($p) = xplan($t, [ d110({ device=>'srv-web01.local', instances=>{ key=>['G:','E:'], missing=>'warn' } }) ]);
	is(errs($p), '', 'missing warn: sin error');
	like(warns($p), qr/la clave 'G:' no corresponde/, 'missing warn: aviso');
	like(ntext($p), qr/\+ E:; ya tenia 1/, 'missing warn: anade las que si estan');
	($p) = xplan($t, [ d110({ device=>'srv-x.local', instances=>{ key=>['C:'] } }) ]);
	like(errs($p), qr/la clave 'C:' corresponde a 2 instancias \(iid 1, 2\): afinar con label_like o con iid/, 'una clave de dos instancias: error');
	($p) = xplan($t, [ d110({ device=>'srv-x.local', instances=>{ label_like=>'Label:B' } }) ]);
	like(ntext($p), qr/dispositivos \+ srv-x\.local \(\+ C:\)$/, 'dos C: en el mismo equipo: label_like las distingue');
	($p) = xplan($t, [ ar(id=>100, name=>'CPU alta - NOC', monitor=>'CPU alta', devices=>[ { device=>'srv-web01.local', instances=>{ key=>['C:'] } } ]) ]);
	like(errs($p), qr/"instances": sus metricas con este monitor no tienen instancias \(basta con el dispositivo\)/, 'instances en un monitor de metricas sin instancias: error');
	($p) = xplan($t, [ ar(name=>'S', monitor=>'mon_snmp', transports=>['NOC'], devices=>[ { device=>'srv-web01.local', instances=>{ key=>['C:'] } } ]) ]);
	like(errs($p), qr/"instances" no vale con mon_snmp/, 'instances con mon_snmp: error');
}
{
	# A row of the whole device (no mname): it lacks nothing. A row no longer active: a warning
	my $t = disks();
	push @{$t->{n2d}}, { nid=>110, dev=>2, iid=>'ALL', hiid=>'none', mname=>'', status=>0 };
	my ($p) = xplan($t, [ d110('srv-web02.local') ]);
	is(scalar @{$p->{actions}}.'|'.errs($p).'|'.warns($p), '0||', 'fila de todo el dispositivo: completo, nada que anadir');
	($p) = xplan($t, [ d110({ device=>'srv-web02.local', instances=>{ key=>['/'] } }) ]);
	like(warns($p), qr/fila de todo el dispositivo \(sin metrica\): el motor avisa de todas sus metricas/, 'fila de todo el dispositivo con instances: aviso');
	$t = disks();
	push @{$t->{n2d}}, { nid=>110, dev=>1, iid=>'9', hiid=>'hd1-9', mname=>'disk_mibhost-9', status=>0 };
	($p) = xplan($t, [ d110('srv-web01.local') ]);
	like(warns($p), qr/'srv-web01\.local': disk_mibhost-9 esta en el aviso y ya no es una metrica activa con 'Disco > 90' \(s_dk-gggg\): no se quita/, 'fila de una metrica que ya no esta activa: aviso');
	like(ntext($p), qr/\+ E:, F:; ya tenia 2/, 'fila que ya no esta activa: las que faltan, igual');
}
{
	# A new response with a selector: written in the apply, read again there
	my $t = disks();
	my ($p,$e,$p2) = run($t, [ ar(name=>'Disco - Guardia', monitor=>'Disco > 90', transports=>['Guardia'],
		devices=>[ { device=>'srv-web01.local', instances=>{ key=>['C:','F:'] } }, 'srv-web02.local' ]) ]);
	is(errs($p), '', 'crear con selector: sin errores');
	like(ntext($p), qr/dispositivos srv-web01\.local \(\+ C:, F:\), srv-web02\.local \(\+ \/, \/boot\)$/, 'crear con selector: el plan');
	my ($n) = grep { $_->{name} eq 'Disco - Guardia' } @{$t->{notif}};
	is_deeply([ sort map { "$_->{dev}:$_->{mname}" } grep { $_->{nid}==$n->{id_cfg_notification} } @{$t->{n2d}} ],
				 [ '1:disk_mibhost-1', '1:disk_mibhost-3', '2:disk_mibhost-1', '2:disk_mibhost-2' ], 'crear con selector: C: y F: de srv-web01, todo srv-web02');
	is(scalar @{$p2->{actions}}.'|'.errs($p2), '0|', 'crear con selector: aplicar dos veces no cambia nada');
}
{
	# export: the selector when it lacks instances, so that applying it changes nothing
	my $t = disks();
	push @{$t->{n2d}}, { nid=>110, dev=>2, iid=>'1', hiid=>'hd2-1', mname=>'disk_mibhost-1', status=>0 }, { nid=>110, dev=>2, iid=>'2', hiid=>'hd2-2', mname=>'disk_mibhost-2', status=>0 },
						  { nid=>110, dev=>4, iid=>'1', hiid=>'hd4-1', mname=>'disk_mibhost-1', status=>0 };
	my ($r,$w) = $AR->export_one(ctx($t), 110);
	is_deeply($r->{devices}, [ { device=>'srv-web01.local', instances=>{ key=>['C:'] } }, 'srv-web02.local', { device=>'srv-x.local', instances=>{ iid=>['1'] } } ],
				 'export: con selector si le faltan (por iid si la clave se repite); el nombre si las tiene todas');
	is_deeply($w, [], 'export: sin avisos');
	my ($p) = xplan($t, [ JSON->new->decode(JSON->new->encode($r)) ]);
	is(scalar @{$p->{actions}}.'|'.errs($p).'|'.warns($p), '0||', 'export con selectores aplicado: sin cambios ni avisos');
	push @{$t->{n2d}}, { nid=>110, dev=>3, iid=>'5', hiid=>'x', mname=>'disk_mibhost-5', status=>0 };
	($r,$w) = $AR->export_one(ctx($t), 110);
	ok(! (grep { ! ref($_) && /srv-db01/ } @{$r->{devices}}), 'export: un dispositivo con filas que ya no estan activas no se exporta');
	like(join("\n", @$w), qr/'srv-db01\.local': sus filas del aviso ya no son metricas activas con el monitor: no se exporta/, 'export: y lo avisa');
}

{
	# "exact" (B2, 8-dic-2026): the response is left with exactly what the state asks for
	my $v = sub { my ($n,$e) = $AR->validate({ kind=>'alert-response', name=>'A', monitor=>'m', @_ }); return ($n,$e // ''); };
	my ($n,$e) = $v->(devices=>{ exact=>[ 'a.local', { device=>'b.local', instances=>{ key=>['C:'] } } ] });
	is($e.'|'.join(',', @{$n->{devices}}).'|'.($n->{_dexact} // 0), '|a.local,b.local|1', 'exact: lista exacta, con selector');
	($n,$e) = $v->(devices=>{ exact=>[] });
	is($e.'|'.scalar(@{$n->{devices}}).'|'.$n->{_dexact}, '|0|1', 'exact: lista vacia vale (sin dispositivos)');
	(undef,$e) = $v->(devices=>{ exact=>'a.local' });
	like($e, qr/\{"exact": \[\.\.\.\]\} tiene que llevar una lista/, 'exact: no es una lista');
	(undef,$e) = $v->(devices=>{ todos=>[] });
	like($e, qr/clave desconocida 'todos'/, 'exact: otra clave');

	my $t = disks();
	push @{$t->{n2d}}, { nid=>110, dev=>1, iid=>'2', hiid=>'hd1-2', mname=>'disk_mibhost-2', status=>0 },
						  { nid=>110, dev=>1, iid=>'9', hiid=>'hd1-9', mname=>'disk_mibhost-9', status=>0 },
						  { nid=>110, dev=>2, iid=>'1', hiid=>'hd2-1', mname=>'disk_mibhost-1', status=>0 },
						  { nid=>110, dev=>4, iid=>'1', hiid=>'hd4-1', mname=>'disk_mibhost-1', status=>0 },
						  { nid=>111, dev=>2, iid=>'2', hiid=>'hd2-2', mname=>'disk_mibhost-2', status=>0 };
	my $x = sub { return ar(id=>110, name=>'Disco - NOC', monitor=>'Disco > 90', devices=>{ exact=>[ @_ ] }); };
	my ($p) = xplan($t, [ ar(id=>110, name=>'Disco - NOC', monitor=>'Disco > 90', devices=>[ { device=>'srv-web01.local', instances=>{ key=>['C:'] } } ]) ]);
	is(scalar @{$p->{actions}}, 0, 'sin exact: no se quita nada (como antes)');
	my ($p1,$e1,$p2) = run($t, [ $x->({ device=>'srv-web01.local', instances=>{ key=>['C:','F:'] } }) ]);
	is(errs($p1), '', 'exact: sin errores');
	like(ntext($p1), qr/^110 'Disco - NOC': dispositivos \+ srv-web01\.local \(\+ F:; ya tenia 1\); dispositivos - srv-web01\.local \(E:, disk_mibhost-9\), srv-web02\.local \(1 fila\), srv-x\.local \(1 fila\)$/,
		 'exact: el plan dice lo que anade y cada fila que quita');
	like(CNMControl::Core::plan_text($p1), qr/QUITA: alert-response\.devices en 3/, 'exact: el resumen cuenta los dispositivos de los que quita');
	is_deeply($e1, [], 'exact: aplica');
	is_deeply([ sort map { "$_->{dev}:$_->{mname}" } grep { $_->{nid}==110 } @{$t->{n2d}} ], [ '1:disk_mibhost-1', '1:disk_mibhost-3' ], 'exact: queda exactamente C: y F: de srv-web01');
	is(scalar(grep { $_->{nid}==111 } @{$t->{n2d}}), 1, 'exact: no toca otros avisos');
	is(scalar @{$p2->{actions}}.'|'.errs($p2).'|'.warns($p2), '0||', 'exact: aplicar dos veces no cambia nada');

	$t = disks();
	push @{$t->{n2d}}, { nid=>110, dev=>2, iid=>'ALL', hiid=>'none', mname=>'', status=>0 };
	($p) = xplan($t, [ $x->('srv-web01.local', 'srv-web02.local') ]);
	like(ntext($p), qr/dispositivos \+ srv-web01\.local \(\+ E:, F:; ya tenia 1\) \(1 ya completos\)$/, 'exact: una fila de todo el dispositivo, sin instances, se queda');
	my ($q1,$f1,$q2) = run($t, [ $x->('srv-web01.local', { device=>'srv-web02.local', instances=>{ key=>['/boot'] } }) ]);
	like(ntext($q1), qr/dispositivos \+ srv-web01\.local \(\+ E:, F:; ya tenia 1\), srv-web02\.local \(\+ \/boot\); dispositivos - srv-web02\.local \(todo el dispositivo\)$/,
		 'exact con instances: la fila de todo el dispositivo se cambia por las que elige');
	is_deeply([ sort map { $_->{mname} } grep { $_->{nid}==110 && $_->{dev}==2 } @{$t->{n2d}} ], [ 'disk_mibhost-2' ], 'exact con instances: queda /boot');
	is(scalar @{$q2->{actions}}, 0, 'exact con instances: aplicar dos veces no cambia nada');

	$t = disks();
	($p1,$e1,$p2) = run($t, [ ar(id=>110, name=>'Disco - NOC', monitor=>'Disco > 90', devices=>{ exact=>[] }) ]);
	like(ntext($p1), qr/dispositivos - srv-web01\.local \(1 fila\)$/, 'exact vacio: quita todos');
	like(warns($p1), qr/lo deja sin dispositivos/, 'exact vacio: lo avisa');
	is(scalar(grep { $_->{nid}==110 } @{$t->{n2d}}), 0, 'exact vacio: sin filas');
	($p) = xplan($t, [ ar(name=>'Disco - NOC', monitor=>'Disco > 90', transports=>['NOC'], devices=>{ exact=>[ 'srv-web01.local' ] }) ]);
	like(errs($p), qr/ya existe el aviso 110 .* difiere en: .*dispositivos/, 'exact sin id en uno que existe: error (A2)');

	$t = disks();
	push @{$t->{n2d}}, { nid=>110, dev=>2, iid=>'1', hiid=>'hd2-1', mname=>'disk_mibhost-1', status=>0 };
	$t->{fail_do} = 'AND id_device=\\?$';
	($p1,$e1) = run($t, [ $x->('srv-web01.local') ]);
	like(join("\n", @$e1), qr/deshecho/, 'exact: un fallo al quitar deshace todo');
	is(scalar(grep { $_->{nid}==110 } @{$t->{n2d}}), 2, 'exact: tras el fallo, las filas como estaban');
}

#--- delete (0060: B1, B3, B5, B8, B11) -----------------------------------------
{
	my $v = sub { my ($n,$e) = $AR->validate({ kind=>'alert-response', @_ }); return ($n,$e // ''); };
	my ($n,$e) = $v->(id=>100, name=>' CPU alta - NOC ', state=>'absent');
	is($e.'|'.join(',', map { "$_=$n->{$_}" } sort keys %$n), '|absent=1,id=100,kind=alert-response,name=CPU alta - NOC', 'absent: id y name');
	(undef,$e) = $v->(id=>100, state=>'absent');
	like($e, qr/hacen falta su "id" y su "name"/, 'absent sin name: error');
	(undef,$e) = $v->(name=>'X', state=>'absent');
	like($e, qr/hacen falta su "id" y su "name"/, 'absent sin id: error');
	(undef,$e) = $v->(id=>100, name=>'X', monitor=>'m', state=>'absent');
	like($e, qr/solo van "id" y "name" \(sobran: monitor\)/, 'absent con otras claves: error');
	(undef,$e) = $v->(id=>100, name=>'X', state=>'borrado');
	like($e, qr/state: "absent" \(borrarlo\) o "present"/, 'state no valido');
	($n,$e) = $v->(name=>'A', monitor=>'m', state=>'present');
	is($e, '', 'state present: como sin state');

	my (undef,$ep) = validate_state({ version=>1, resources=>[ { kind=>'alert-response', id=>100, name=>'CPU alta - NOC', state=>'absent', _from_profile=>1 } ] });
	like(join(' ',@$ep), qr/solo desde un fichero con -f, nunca desde un perfil o un inventario/, 'absent desde un perfil: error (B11)');
	my ($bk) = validate_state({ version=>1, resources=>[ { kind=>'alert-response', name=>'A', monitor=>'CPU alta', transports=>['NOC'], _from_profile=>1 } ] });
	ok($bk->{'alert-response'}, 'desde un perfil, sin absent: valido');

	my $t = base();
	$t->{n2a} = [ [100,21] ];
	$t->{sent} = [ { nid=>100, id=>9001, msg=>"CPU 'alta'" }, { nid=>100, id=>9002, msg=>'x' }, { nid=>101, id=>9003, msg=>'y' } ];
	my $del = ar(id=>100, name=>'CPU alta - NOC', state=>'absent');
	my ($p) = xplan($t, [ $del ]);
	is(errs($p), '', 'borrar: sin errores');
	is(ntext($p), "100 'CPU alta - NOC' (monitor s_cpu-aaaa): se borran 1 dispositivo, 1 transporte, 1 aplicacion, 2 avisos enviados (historico)", 'borrar: el plan dice todo lo que borra');
	like(CNMControl::Core::plan_text($p), qr/BORRA: alert-response en 1/, '... y BORRA lo cuenta');
	is_deeply(CNMControl::Core::delete_counts($p), { 'alert-response'=>1 }, 'delete_counts');
	($p) = xplan($t, [ ar(id=>100, name=>'Otro nombre', state=>'absent') ]);
	like(errs($p), qr/el aviso 100 se llama 'CPU alta - NOC', no 'Otro nombre': no se borra/, 'id y nombre que no coinciden: error (B5)');
	($p) = xplan($t, [ ar(id=>999, name=>'Ya no esta', state=>'absent') ]);
	is(scalar(@{$p->{actions}}).'|'.errs($p).'|'.$p->{unchanged}, '0||1', 'ya borrado: sin cambios');
	(undef,$ep) = validate_state({ version=>1, resources=>[ $del, ar(id=>100, name=>'CPU alta - NOC', monitor=>'CPU alta') ] });
	like(join(' ',@$ep), qr/repetido con valores distintos/, 'borrar y cambiar el mismo aviso: error');

	# The copy (B8)
	my $dir = tempdir(CLEANUP=>1);
	my ($pb,$cb) = xplan($t, [ $del ]);
	my $lim = { max_delete=>{ 'alert-response'=>10 }, backup=>{ max_mb=>2048, min_free_pct=>20 } };
	my $um = umask(000);
	my ($sum,$be) = CNMControl::Core::backup_deletes($cb,$pb,"$dir/backup",$lim, sub { return (50e9, 84e9); });
	umask($um);
	is($be // '', '', 'copia: sin errores');
	is("$sum->{objects}|$sum->{rows}", '1|6', 'copia: 1 objeto, 6 filas (aviso, transporte, aplicacion, dispositivo, 2 avisos enviados)');
	ok(-f "$dir/backup/$_", "copia: $_") foreach (qw(manifest.json state.json db.sql LEEME.txt));
	is(sprintf('%04o', (stat("$dir/backup"))[2] & 07777), '0700', 'copia: el directorio, 0700');
	is(join(',', map { sprintf('%04o', (stat("$dir/backup/$_"))[2] & 07777) } qw(manifest.json state.json db.sql LEEME.txt)), '0600,0600,0600,0600', 'copia: los ficheros, 0600 (con umask 000, como actionsd)');
	my ($s0,$be0) = CNMControl::Core::backup_deletes($cb,$pb,"$dir/backup",$lim, sub { return (50e9, 84e9); });
	like($be0, qr/ya existe: no se escribe la copia encima/, 'copia: nunca encima de otra');
	my $sql = do { local $/; open(my $fh,'<:raw',"$dir/backup/db.sql"); <$fh> };
	like($sql, qr/^SET NAMES utf8;\nSTART TRANSACTION;\n/m, 'db.sql: una transaccion');
	like($sql, qr/INSERT INTO cfg_notifications \(.*`id_cfg_notification`.*\) VALUES \(.*'100'.*'CPU alta - NOC'/, 'db.sql: el aviso con su id');
	like($sql, qr/INSERT INTO notifications .*'CPU ''alta'''/, 'db.sql: el historico, con las comillas escapadas');
	like($sql, qr/COMMIT;\n$/, 'db.sql: COMMIT al final');
	my $st = JSON->new->decode(do { local $/; open(my $fh,'<:raw',"$dir/backup/state.json"); <$fh> });
	is(join('|', $st->{resources}[0]{name}, (exists $st->{resources}[0]{id} ? 'con id' : 'sin id'), $st->{resources}[0]{monitor}), 'CPU alta - NOC|sin id|s_cpu-aaaa', 'state.json: para crearlo de nuevo (sin id)');
	my ($s2,$be2) = CNMControl::Core::backup_deletes($cb,$pb,"$dir/b2",$lim, sub { return (10e9, 84e9); });
	like($be2, qr/quedaria un 12% libre y el minimo es 20% \(backup\.min_free_pct\): no se borra nada/, 'copia: menos del 20 % libre, error');
	ok(! -d "$dir/b2", '... y no escribe nada');
	($s2,$be2) = CNMControl::Core::backup_deletes($cb,$pb,"$dir/b3",$lim, sub { return (); });
	like($be2, qr/no se puede saber el espacio libre/, 'copia: sin saber el espacio libre, error');
	($s2,$be2) = CNMControl::Core::backup_deletes($cb,$pb,"$dir/b4",{ %$lim, backup=>{ max_mb=>0, min_free_pct=>20 } }, sub { return (50e9, 84e9); });
	like($be2, qr/el tope es 0 MB \(backup\.max_mb\)/, 'copia: por encima de backup.max_mb, error');

	# Limits (B11)
	is_deeply(CNMControl::Core::check_deletes($pb,$lim,undef), [], 'tope: 1 de 10, bien');
	like(join(' ',@{CNMControl::Core::check_deletes($pb,{ max_delete=>{ 'alert-response'=>0 } },undef)}), qr/borra 1 alert-response y el tope \(max_delete\.alert-response, cnm-control list limits\) es 0: --max-delete 1 para este apply/, 'tope 0: error');
	like(join(' ',@{CNMControl::Core::check_deletes($pb,{ max_delete=>{} },undef)}), qr/el tope .* es 0/, 'un tipo sin tope no borra nada');
	is_deeply(CNMControl::Core::check_deletes($pb,{ max_delete=>{ 'alert-response'=>0 } },1), [], '--max-delete 1: sustituye al tope');

	# Apply
	my ($p1,$e1,$p2) = run($t, [ $del ]);
	is_deeply($e1, [], 'borrar: aplica');
	ok(! (grep { $_->{id_cfg_notification}==100 } @{$t->{notif}}), '... el aviso, borrado');
	is(join(',', scalar(grep { $_->[0]==100 } @{$t->{n2t}}), scalar(grep { $_->[0]==100 } @{$t->{n2a}}), scalar(grep { $_->{nid}==100 } @{$t->{n2d}}), scalar(grep { $_->{nid}==100 } @{$t->{sent}})), '0,0,0,0',
		'... con sus transportes, aplicaciones, dispositivos e historico (sin huerfanos, 4.161)');
	is(scalar(grep { $_->{id_cfg_notification}==101 } @{$t->{notif}}).'|'.scalar(grep { $_->{nid}==101 } @{$t->{sent}}), '1|1', '... los demas avisos, intactos');
	is(scalar(@{$p2->{actions}}).'|'.errs($p2), '0|', '... y el plan repetido, sin cambios');

	# Precondition: renamed in the console between plan and apply
	$t = base();
	my ($pc,$cc) = xplan($t, [ ar(id=>101, name=>'Trafico - NOC', state=>'absent') ]);
	_n_rename($t,101,'Renombrado');
	my $ec = apply_plan($cc,$pc);
	like(join(' ',@$ec), qr/ahora se llama 'Renombrado' \(cambiado despues del plan\): no se borra/, 'precondicion: nombre cambiado entre plan y apply');
	ok((grep { $_->{id_cfg_notification}==101 } @{$t->{notif}}), '... y no borra nada');

	# Audit: one row per object deleted
	my $rows = CNMControl::Audit::audit_delete_rows(plan=>$pb, ok=>1, errors=>[], run=>'/store/runs/20261209-120000-apply', backup=>{ dir=>'/store/runs/20261209-120000-apply/backup' },
																	origin=>'x.json', user=>'root', t0=>1, t1=>2, saved_plan=>'20261209-115900-abcdef');
	is(scalar(@$rows), 1, 'auditoria: una fila por objeto borrado');
	is("$rows->[0]{name}|$rows->[0]{descr}|$rows->[0]{rc}", "cnm-control-20261209-120000-b1|cnm-control borra alert-response 100 'CPU alta - NOC'|0", '... con su nombre y lo que borra');
	like($rows->[0]{rcstr}, qr/^OK: 100 .*se borran .*; copia en \/store\/runs\/20261209-120000-apply\/backup/, '... lo que arrastra y donde esta la copia');
	like($rows->[0]{params}, qr/;delete=copia$/, '... y si hubo copia');
	$rows = CNMControl::Audit::audit_delete_rows(plan=>$pb, ok=>1, errors=>[], run=>'/r/x-apply', backup=>{ none=>1 }, origin=>'x', user=>'root', t0=>1, t1=>2);
	like($rows->[0]{rcstr}.$rows->[0]{params}, qr/sin copia previa \(--no-backup\).*delete=sin-copia$/, '--no-backup queda en la auditoria');
}
{
	# Limits: product file and, over it, the installation (only the keys that change)
	my $dir = tempdir(CLEANUP=>1);
	my $w = sub { my ($f,$x)=@_; open(my $fh,'>',$f); print $fh $x; close($fh); };
	local $CNMControl::Limits::PRODUCT_FILE = "$dir/p.json";
	local $CNMControl::Limits::LOCAL_FILE = "$dir/l.json";
	$w->("$dir/p.json", '{"comment":"x","max_delete":{"alert-response":10,"device":1},"backup":{"max_mb":2048,"min_free_pct":20}}');
	my ($l,$src,$e) = CNMControl::Limits::load_limits();
	is(($e // '')."|$l->{max_delete}{'alert-response'}|$src->{'max_delete.alert-response'}", "|10|$dir/p.json", 'topes del producto');
	$w->("$dir/l.json", '{"max_delete":{"alert-response":3}}');
	($l,$src,$e) = CNMControl::Limits::load_limits();
	is(($e // '')."|$l->{max_delete}{'alert-response'}|$src->{'max_delete.alert-response'}|$l->{max_delete}{device}", "|3|$dir/l.json|1", 'la instalacion cambia solo lo suyo');
	$w->("$dir/l.json", '{"max_delete":{"alert-response":"tres"}}');
	(undef,undef,$e) = CNMControl::Limits::load_limits();
	like($e, qr/l\.json: max_delete\.alert-response: un entero .*: no se borra nada hasta corregirlo/, 'un fichero de la instalacion mal escrito: error, no los del producto');
	$w->("$dir/l.json", '{"max_delete":{"aviso":3}}');
	(undef,undef,$e) = CNMControl::Limits::load_limits();
	like($e, qr/max_delete\.aviso: tipo desconocido/, 'tipo desconocido: error');
	$w->("$dir/l.json", '{ no es json');
	(undef,undef,$e) = CNMControl::Limits::load_limits();
	like($e, qr/JSON no valido: no se borra nada/, 'JSON no valido: error');
	unlink("$dir/l.json");
	$w->("$dir/p.json", '{"max_delete":{}}');
	(undef,undef,$e) = CNMControl::Limits::load_limits();
	like($e, qr/falta backup\.max_mb/, 'el del producto sin backup: error');
	local $CNMControl::Limits::PRODUCT_FILE = "$FindBin::Bin/../rules/limits.json";
	($l,undef,$e) = CNMControl::Limits::load_limits();
	is(($e // '').'|'.join(',', map { "$_=$l->{max_delete}{$_}" } sort keys %{$l->{max_delete}}).'|'.join(',', map { "$_=$l->{backup}{$_}" } sort keys %{$l->{backup}}),
		'|alert-response=10,device=1,device-type=2,field=1,metric=50,metric-def=2,monitor=10,ticket-type=2,view=5,view-type=2|max_mb=2048,min_free_pct=20', 'rules/limits.json: los topes decididos (B8, B11, V4; S21)');
}

#--- list and export ---------------------------------------------------------------------
{
	my $t = base();
	my $c = ctx($t);
	my ($l) = $AR->listing($c, {});
	is_deeply([ map { $_->{id} } @$l ], [ 100, 102, 103, 101 ], 'list: todos, por nombre');
	my ($x) = grep { $_->{id}==100 } @$l;
	is_deeply($x, { id=>100, aviso=>'CPU alta - NOC', monitor=>'CPU alta (s_cpu-aaaa)', severidad=>'roja', dispositivos=>1, transportes=>'NOC', aplicaciones=>'' }, 'list: una fila');
	unlike(JSON->new->canonical(1)->encode($l), qr/\@ejemplo\.local/, 'list: nunca el destino de un transporte');
	($l) = $AR->listing($c, { search=>'nOc' });
	is_deeply([ map { $_->{id} } @$l ], [ 100, 101 ], 'list --search (nombre, sin mayusculas)');
	($l) = $AR->listing($c, { monitor=>'trafico' });
	is_deeply([ map { $_->{id} } @$l ], [ 101 ], 'list --monitor (causa)');
	($l) = $AR->listing($c, { device=>'srv-web01.local' });
	is_deeply([ map { $_->{id} } @$l ], [ 101 ], 'list --device');
	($l) = $AR->listing($c, { transport=>'guardia' });
	is_deeply([ map { $_->{id} } @$l ], [ 103 ], 'list --transport');
	my (undef,$e) = $AR->listing($c, { device=>'nadie.local' });
	like($e, qr/no hay ningun dispositivo 'nadie\.local'/, 'list --device que no existe');
	($l) = $AR->listing($c, { search=>'zzz' });
	is_deeply($l, [], 'list: ninguno');
	($x) = grep { $_->{id}==102 } @{ ($AR->listing($c, {}))[0] };
	is($x->{monitor}, '(sin monitor)', 'list: un huerfano (S2)');

	my ($r,$w) = $AR->export_one($c, 100);
	is_deeply($r, { kind=>'alert-response', id=>100, name=>'CPU alta - NOC', monitor=>'s_cpu-aaaa', notify_on_clear=>JSON::true, app_on_clear=>JSON::false, app_immediate=>JSON::false,
						 multi_severity_once=>JSON::false, window=>300, template=>'T1', title_template=>'', transports=>['NOC'], apps=>[], devices=>['srv-db01.local'] }, 'export: el aviso con su id');
	my ($p) = xplan($t, [ JSON->new->decode(JSON->new->encode($r)) ]);
	is(scalar @{$p->{actions}}.'|'.errs($p), '0|', 'export aplicado: sin cambios');
	($r) = $AR->export_one($c, 103);
	is($r->{severity}, 'orange', 'export: severity de un monitor multiseveridad');
	($p) = xplan($t, [ JSON->new->decode(JSON->new->encode($r)) ]);
	is(scalar @{$p->{actions}}.'|'.errs($p), '0|', 'export multiseveridad aplicado: sin cambios');
	(undef,$e) = $AR->export_one($c, 102);
	like($e, qr/no tiene monitor/, 'export de un huerfano: error');
	(undef,$e) = $AR->export_one($c, 555);
	like($e, qr/el aviso 555 no existe/, 'export de uno que no existe');
	push @{$t->{n2a}}, [ 101, 22 ];
	($r) = $AR->export_one(ctx($t), 101);
	is_deeply($r->{apps}, [ '22' ], 'export: una aplicacion de nombre repetido, por su numero');
}

done_testing();
