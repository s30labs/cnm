#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of "candidates" in the descriptor (phase 1 of the assistant; cnm-docs,
# PROY-CNM-Metricas-Nuevas-Plan 4.5, D1): the family asks for its candidates with one more
# parameter in its myrange, [-l;Candidatas;$cnm.candidatas;0]. build writes it, import reads it
# back, validate checks it.
#
#   cd /opt/cnm/control && perl t/CTL_plugin_candidates.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use JSON;
use CNMControl::Plugin;

sub dc { return JSON->new->decode(JSON->new->encode($_[0])); }
my $CP = '[-l;Candidatas;$cnm.candidatas;0]';
my $D = {
	version=>1, plugin=>'wmi-services', module=>'linux_metric_wmi_services',
	script=>{ name=>'linux_metric_wmi_services.pl', params=>[ { prefix=>'-n', descr=>'IP', type=>'ip' }, { prefix=>'-u', descr=>'User', default=>'$sec.wmi.user' },
				 { prefix=>'-p', descr=>'Clave', type=>'secret', default=>'$sec.wmi.pwd' }, { prefix=>'-i', descr=>'Indice', default=>'Name' }, { prefix=>'-f', descr=>'Filtro' } ] },
	defaults=>{ apptype=>'SO.WINDOWS' },
	metrics=>[ { subtype=>'xagt_004511', description=>'WMI - SERVICIO SNMP', tag=>'200.SNMP', values=>{ '-f'=>'SNMP' },
					 range=>'wmi-check', range_params=>[ '-n', '-u', '-p' ], candidates=>'1' },
				  { subtype=>'xagt_004512', description=>'OTRA', tag=>'200.X', values=>{ '-f'=>'X' }, range=>'wmi-check', range_params=>[ '-n', '-u', '-p' ] } ] };
is_deeply(CNMControl::Plugin::validate($D), [], 'un descriptor con candidates es valido');
my $r = CNMControl::Plugin::rows($D);
is($r->{cfg_monitor_agent}[0]{myrange}, 'wmi-check,[-n;IP;;2]:[-u;User;$sec.wmi.user;0]:[-p;Clave;$sec.wmi.pwd;1]:'.$CP, 'rows: con candidates, el myrange lleva el parametro de las candidatas al final');
is($r->{cfg_monitor_agent}[1]{myrange}, 'wmi-check,[-n;IP;;2]:[-u;User;$sec.wmi.user;0]:[-p;Clave;$sec.wmi.pwd;1]', 'rows: sin candidates, como siempre');
unlike(join(' ', map { $_->{prefix} } @{$r->{cfg_script_param}}), qr/-l/, 'rows: -l no es un parametro del script');
# import: the rows give back the same descriptor
my ($back,$ie) = CNMControl::Plugin::import_rows($r, 'wmi-services');
is($ie, undef, 'import: sin error');
my ($m1) = grep { $_->{subtype} eq 'xagt_004511' } @{ $back->[0]{metrics} };
my ($m2) = grep { $_->{subtype} eq 'xagt_004512' } @{ $back->[0]{metrics} };
is_deeply([ $m1->{candidates}, $m1->{range_params} // $back->[0]{defaults}{range_params} ], [ '1', [ '-n', '-u', '-p' ] ], 'import: lee candidates, y -l no queda en range_params');
ok(! exists $m2->{candidates}, 'import: la que no lo tiene, sin candidates');
is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($back), $r), [], 'import y rows: las mismas filas');
# validate
sub verr { my ($mut,$re,$name)=@_; my $d=dc($D); $mut->($d); like(join(' | ', @{ CNMControl::Plugin::validate($d) }), $re, $name); }
verr(sub { $_[0]{metrics}[0]{candidates}='2'; }, qr/"candidates" es 1 o 0/, 'candidates 2: error');
verr(sub { delete $_[0]{metrics}[0]{range}; delete $_[0]{metrics}[0]{range_params}; }, qr/"candidates" necesita "range"/, 'candidates sin range: error');
verr(sub { $_[0]{metrics}[0]{cfg}='2'; }, qr/"candidates" solo en una metrica sin instancias/, 'candidates en una cfg 2: error');
{ my $d=dc($D); $d->{metrics}[0]{candidates}='0'; is(CNMControl::Plugin::rows($d)->{cfg_monitor_agent}[0]{myrange}, $r->{cfg_monitor_agent}[1]{myrange}, 'candidates 0: el myrange de siempre'); }
{ my $d=dc($D); delete $d->{metrics}[$_]{candidates} foreach (0,1); $d->{defaults}{candidates}='1';
  is(CNMControl::Plugin::rows($d)->{cfg_monitor_agent}[1]{myrange}, $r->{cfg_monitor_agent}[0]{myrange}, 'candidates en defaults: vale para todas'); }

done_testing();
