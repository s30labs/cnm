#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# CNM_actions_cnmcontrol.t - The internal action cnm-control of actionsd
#	(PROY-CNM-cnm-control-Diseno 5.2): it runs cnm-control run-job <id> and returns the result
#	that run-job leaves in state/queue/<id>.result.
#
#	Self-contained: CNM_SUPPORT_DIR in a temporary directory and a false cnm-control that
#	writes the result it is told. With SIGCHLD ignored, as in actions_manager.
#
#	cd /opt/crawler/bin && perl t/CNM_actions_cnmcontrol.t
#-------------------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use JSON;

my $tmp = tempdir(CLEANUP=>1);
$ENV{CNM_SUPPORT_DIR} = "$tmp/support";
my $QD = "$tmp/support/cnm-control/state/queue";
require File::Path; File::Path::make_path($QD, { mode=>0700 });

require Crawler::Actions;
my $act = Crawler::Actions->new('cfg'=>{}, 'log_level'=>'info', 'role'=>'daemon');
{ no warnings qw(redefine once); *Crawler::Actions::log = sub { }; }

# The false cnm-control: it writes its arguments and, as $ENV{FAKE_MODE} says, the result
my $BIN = "$tmp/cnm-control";
open(my $fh,'>',$BIN) or die; print $fh <<'EOF'; close($fh); chmod(0755,$BIN);
#!/usr/bin/perl
use strict; use JSON;
my ($cmd,$id)=@ARGV;
open(my $a,'>',"$ENV{CNM_SUPPORT_DIR}/args"); print $a join(' ',@ARGV); close($a);
my $f="$ENV{CNM_SUPPORT_DIR}/cnm-control/state/queue/$id.result";
my $m=$ENV{FAKE_MODE};
if ($m eq 'ok')    { open(my $r,'>',$f); print $r JSON->new->encode({ rc=>0, rcstr=>'OK (/x/runs/1-apply)' }); close($r); exit 0; }
if ($m eq 'error') { open(my $r,'>',$f); print $r JSON->new->encode({ rc=>1, rcstr=>'ERROR: el plan tiene errores' }); close($r); exit 1; }
if ($m eq 'bad')   { open(my $r,'>',$f); print $r '{"rc":"x"}'; close($r); exit 0; }
exit 7;		# 'none': no result
EOF
$Crawler::Actions::CNMCONTROL_BIN = $BIN;
my $ID = '20261202-130000-abcdef';
sub run { my ($mode,$params)=@_; $ENV{FAKE_MODE}=$mode; unlink("$QD/$ID.result");
		  local $SIG{CHLD}='IGNORE';		# as actions_manager (Actions.pm)
		  return [ Crawler::Actions::int_cnmcontrol($act,undef,undef,undef,{ params=>(defined $params ? $params : "job=$ID;origin=f.csv") }) ]; }

is(ref($act->internal_actions()->{'cnm-control'}), 'CODE', 'la tarea cnm-control es una accion interna');
is($act->internal_actions()->{'cnm-control'}, \&Crawler::Actions::int_cnmcontrol, 'y la ejecuta int_cnmcontrol');

is_deeply(run('ok'), [0,'OK (/x/runs/1-apply)'], 'bien: el rc y el rcstr del resultado');
open(my $ah,'<',"$ENV{CNM_SUPPORT_DIR}/args"); my $args=<$ah>; close($ah);
is($args, "run-job $ID", 'bien: con run-job y el identificador');
is_deeply(run('error'), [1,'ERROR: el plan tiene errores'], 'error: el rc y el rcstr del resultado');
my $r = run('none');
is($r->[0], 1, 'sin resultado: rc 1');
like($r->[1], qr/no ha dejado resultado \(salida 7\)/, 'sin resultado: con el codigo de salida real, aunque SIGCHLD este ignorado');
like(run('bad')->[1], qr/no ha dejado resultado/, 'resultado no valido: como si no lo hubiera');
foreach my $p ('', 'job=../x', "job=$ID x", "origin=a;job=$ID", 'job=20261202-130000-ABCDEF') {
	my $x = run('ok',$p);
	is_deeply([ $x->[0], ($x->[1] =~ /parametros no validos/ ? 1 : 0) ], [1,1], "parametros '$p': no validos, no se ejecuta nada");
}
{
	local $Crawler::Actions::CNMCONTROL_BIN = "$tmp/no-existe";
	like(run('ok')->[1], qr/no existe/, 'sin cnm-control: rc 1 y lo dice');
}
done_testing();
