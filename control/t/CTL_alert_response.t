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

my $AR = 'CNMControl::Kind::AlertResponse';

#--- Fake database ----------------------------------------------------------------
package FakeAR;
sub new { my $c=shift; return bless { t=>shift, log=>[] }, $c; }
sub _ci { my $s=shift; $s='' if (! defined $s); $s =~ s/^\s+|\s+$//g; return lc $s; }		# the collation: no case, no spaces at the end
sub _n { my ($t,$id)=@_; my ($n)=grep { $_->{id_cfg_notification}==$id } @{$t->{notif}}; return $n; }
sub _tpl { my ($t,$d)=@_; return map { my $tm=$_; map { +{ %$_, id_dev=>$tm->{id_dev}, subtype=>$tm->{subtype}, type=>$tm->{type} } } @{$tm->{rows}} } grep { $_->{id_dev}==$d } @{$t->{tpl}}; }
my $COLS = 'id_cfg_notification,monitor,name,severity,type,type_app,type_run,type_mwatch,wsize,template,title_template';
sub selectall_arrayref {
my ($s,$q,$attr,@b)=@_; my $t=$s->{t}; push @{$s->{log}}, $q;
	my $slice = $attr && $attr->{Slice};
	my @r;
	if    ($q eq 'SELECT monitor,lapse,cfg,port,description FROM cfg_monitor') { @r = map { [ $_, 300, $t->{cm}{$_}{cfg}, 0, $t->{cm}{$_}{description} ] } sort keys %{$t->{cm}}; }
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
	elsif ($q =~ /^SELECT DISTINCT id_cfg_notification,id_device FROM cfg_notification2device WHERE id_cfg_notification IN/) { my %i=map{$_=>1}@b; my %u=();
		$u{"$_->{nid}|$_->{dev}"}=[ $_->{nid}, $_->{dev} ] foreach (grep { $i{$_->{nid}} } @{$t->{n2d}}); @r = map { $u{$_} } sort keys %u; }
	elsif ($q eq 'SELECT id_register_transport,id_notification_type,name FROM cfg_register_transports') { @r = map { +{ %$_ } } @{$t->{tr}}; }
	elsif ($q =~ /^SELECT a\.id_monitor_app,a\.name,a\.script,s\.script AS script_ok FROM cfg_monitor_apps a LEFT JOIN cfg_monitor_agent_script s ON s\.script=a\.script WHERE a\.ready=1$/) {
		@r = map { +{ id_monitor_app=>$_->{id}, name=>$_->{name}, script=>$_->{script}, script_ok=>($t->{scripts}{$_->{script}} ? $_->{script} : undef) } } grep { $_->{ready} } @{$t->{apps}}; }
	elsif ($q =~ /^SELECT DISTINCT b\.id_dev,c\.watch,b\.subtype FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE c\.status=0 AND b\.id_dev IN \(([?,]+)\) AND \(c\.watch IN \(([?,]+)\) OR b\.subtype IN/) {
		my ($nd,$nm)=(($1=~tr/?//),($2=~tr/?//)); my @d=splice(@b,0,$nd); my %m=map{$_=>1} splice(@b,0,$nm); my %u=();
		foreach my $d (@d) { foreach my $x (grep { "$_->{status}" eq '0' && ($m{$_->{watch}//''} || $m{$_->{subtype}}) } _tpl($t,$d)) { $u{"$d|".($x->{watch}//'')."|$x->{subtype}"}=[ $d, $x->{watch}, $x->{subtype} ]; } }
		@r = map { $u{$_} } sort keys %u; }
	elsif ($q =~ /^SELECT DISTINCT b\.id_dev FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE b\.type='snmp' AND c\.status=0 AND b\.id_dev IN/) {
		my %u=(); foreach my $d (@b) { $u{$d}=1 if (grep { $_->{type} eq 'snmp' && "$_->{status}" eq '0' } _tpl($t,$d)); } @r = map { [$_] } sort keys %u; }
	elsif ($q =~ /^SELECT c\.hiid FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE b\.type='snmp' AND c\.status=0 AND b\.id_dev=\? ORDER BY c\.hiid LIMIT 1$/) {
		my @h = sort map { $_->{hiid} } grep { $_->{type} eq 'snmp' && "$_->{status}" eq '0' } _tpl($t,$b[0]); @r = @h ? ([ $h[0] ]) : (); }
	elsif ($q =~ /^SELECT DISTINCT c\.iid,c\.hiid,c\.mname FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c\.id_template_metric=b\.id_template_metric WHERE c\.status=0 AND b\.id_dev=\? AND \(c\.watch=\? OR b\.subtype=\?\) ORDER BY c\.mname$/) {
		@r = map { [ $_->{iid}, $_->{hiid}, $_->{mname} ] } sort { $a->{mname} cmp $b->{mname} } grep { "$_->{status}" eq '0' && ((($_->{watch}//'') eq $b[1]) || ($_->{subtype} eq $b[2])) } _tpl($t,$b[0]); }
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
	elsif ($q eq 'SELECT DISTINCT d.name,d.domain FROM cfg_notification2device n JOIN devices d ON d.id_dev=n.id_device WHERE n.id_cfg_notification=? ORDER BY d.name,d.domain') {
		my %u=(); foreach my $x (grep { $_->{nid}==$b[0] } @{$t->{n2d}}) { my ($d)=grep { $_->{id_dev}==$x->{dev} } @{$t->{devices}}; $u{"$d->{name}|$d->{domain}"}=[ $d->{name}, $d->{domain} ] if ($d); }
		@r = map { $u{$_} } sort keys %u; }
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
		],
		cm => {
			'w_mon_tcp-1234' => { description=>'Web 8080', severity=>2, cfg=>1 },
			'mon_icmp'  => { description=>'Disponibilidad ICMP', severity=>1, cfg=>1 },
			'disp_icmp' => { description=>'Disponibilidad', severity=>1, cfg=>1 },
			'mon_snmp'  => { description=>'Monitor de variable snmp', severity=>2, cfg=>1 },
			'mon_xagent'=> { description=>'Monitor xagent', severity=>2, cfg=>0 },
		},
		snmp => { cpu=>'Uso de CPU', ifx=>'Trafico de interfaz', disk=>'Disco', mem=>'Memoria' },
		devices => [
			{ id_dev=>1, name=>'srv-web01', domain=>'local', ip=>'10.0.0.1', status=>0 },
			{ id_dev=>2, name=>'srv-web02', domain=>'local', ip=>'10.0.0.2', status=>0 },
			{ id_dev=>3, name=>'srv-db01',  domain=>'local', ip=>'10.0.0.3', status=>1 },
			{ id_dev=>4, name=>'srv-x',     domain=>'local', ip=>'10.0.0.4', status=>0 },
		],
		tpl => [
			{ id_dev=>1, subtype=>'ifx', type=>'snmp', rows=>[ { iid=>'1', hiid=>'h1', mname=>'ifx-1', watch=>'s_if-cccc', status=>0 }, { iid=>'2', hiid=>'h2', mname=>'ifx-2', watch=>'s_if-cccc', status=>0 },
																		 { iid=>'3', hiid=>'h3', mname=>'ifx-3', watch=>'s_if-cccc', status=>1 } ] },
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
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['srv-web02.local']) ], met_plan=>{ 'id:2'=>[ { subtype=>'ifx', watch=>'s_if-cccc' } ] });
	is(errs($p), '', 'dispositivo con una metrica de este estado con ese monitor');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['srv-web02.local']) ], met_plan=>{ 'id:2'=>[ { subtype=>'ifx', watch=>undef } ] });
	like(errs($p), qr/no tiene ninguna metrica activa/, 'la metrica de este estado sin ese monitor no cuenta');
	($p) = xplan($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['nuevo.local']) ], pending=>{ 'nuevo.local'=>1 });
	like(errs($p), qr/'nuevo\.local' no tiene ninguna metrica activa/, 'dispositivo nuevo sin metrica con ese monitor');
	my ($p2,$e2,$p3,$c2) = run($t, [ ar(name=>'X', monitor=>'Trafico alto', transports=>['NOC'], devices=>['nuevo.local']) ], pending=>{ 'nuevo.local'=>1 }, met_plan=>{ 'name:nuevo.local'=>[ { subtype=>'ifx', watch=>'s_if-cccc' } ] });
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
	like(ntext($p), qr/aviso al borrarse no; transportes NOC -> NOC, Guardia; dispositivos \+ srv-web01\.local \(1 ya asociados\)/, 'el plan: transportes, dispositivos (uno ya asociado, con fila ALL) y marca');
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
