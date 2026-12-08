#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# Test of REG-CNM-Deuda 4.157: the aviso of a monitor is sent only for the metrics of the
# device that it has (cfg_notification2device), by their name, as the console shows them
# marked; and the marks (CLR, window) are per alerted metric, reading the ones written before.
# Without database: Crawler::Store::sqlSelectAll is replaced by the rows of the test.
#
#   cd /opt/crawler/bin && perl t/CNM_notifications_instances.t
#-------------------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use Crawler::Store;
use Crawler::Notifications;

#--- get_cfg_post_alert, with the rows of the test ------------------------------------------
my (@AVISOS,@APPS);
{
	no warnings 'redefine';
	*Crawler::Store::sqlSelectAll = sub {
		my ($dbh,$cols,$tables)=@_;
		return [ map { [ @$_ ] } @AVISOS ] if ($tables =~ /cfg_register_transports/);
		return [ map { [ @$_ ] } @APPS ] if ($tables =~ /cfg_monitor_apps/);
		die "query not simulated: $tables";
	};
}
sub av { my ($id,$dev,$dest,$iid,$mname)=@_; return [ $id,$dev,14,1,$dest,"Aviso $id",'s_disk-x',1,2,0,'','','',$iid,$mname ]; }
sub ap { my ($id,$dev,$app,$run,$iid,$mname)=@_; return [ $id,$dev,14,'aname',$app,"Aviso $id",'s_disk-x',1,$run,'s.pl','',30,2,0,'','',$iid,$mname ]; }

# The aviso 241 of wwcnmprd03 (8-dic-2026): E: marked, a row left of Virtual Memory, two
# destinations; a metric without instances (iid ALL, its own name); an application
@AVISOS = ( av(241,387,'a@x','2','disk_mibhost-2'), av(241,387,'a@x','3','disk_mibhost-3'),
				av(241,387,'b@x','2','disk_mibhost-2'), av(241,387,'b@x','3','disk_mibhost-3'),
				av(500,12,'a@x','ALL','cpu_mibhost'),
				av(501,13,'a@x','ALL','') );
@APPS = ( ap(600,387,'Reiniciar',0,'2','disk_mibhost-2'), ap(600,387,'Reiniciar',0,'1','disk_mibhost-1'),
			 ap(601,387,'Ya',1,'2','disk_mibhost-2') );
my $store = bless {}, 'Crawler::Store';
my $cfg = $store->get_cfg_post_alert('dbh');
is_deeply([ sort keys %$cfg ], [ '241-387-a@x', '241-387-b@x', '500-12-a@x', '501-13-a@x', '600-387-Reiniciar', '601-387-Ya' ], 'una entrada por aviso, equipo y destino (o aplicacion), como antes');
is_deeply([ sort keys %{$cfg->{'241-387-a@x'}{'inst'}} ], [ 'disk_mibhost-2', 'disk_mibhost-3' ], 'el aviso guarda las metricas de todas sus filas, no solo la ultima');
is_deeply([ sort keys %{$cfg->{'241-387-b@x'}{'inst'}} ], [ 'disk_mibhost-2', 'disk_mibhost-3' ], 'tambien con el otro destino');
is_deeply([ @{$cfg->{'241-387-a@x'}}{qw(id_dev id_alert_type dest monitor type aviso)} ], [ 387, 14, 'a@x', 's_disk-x', 1, 1 ], 'el resto de datos del aviso, como antes');
is_deeply($cfg->{'500-12-a@x'}{'inst'}, { 'cpu_mibhost'=>1 }, 'una metrica sin instancias (iid ALL): por su nombre');
ok(! $cfg->{'500-12-a@x'}{'all_inst'}, 'iid ALL con nombre no es todo el equipo');
ok($cfg->{'501-13-a@x'}{'all_inst'}, 'una fila sin nombre de metrica: todo el equipo, como antes');
is_deeply([ sort keys %{$cfg->{'600-387-Reiniciar'}{'inst'}} ], [ 'disk_mibhost-1', 'disk_mibhost-2' ], 'aplicacion como tarea: las metricas de todas sus filas');
ok($cfg->{'600-387-Reiniciar'}{'app'} && ! $cfg->{'600-387-Reiniciar'}{'run'}, 'aplicacion como tarea, como antes');
ok($cfg->{'601-387-Ya'}{'run'}, 'aplicacion inmediata, como antes');

#--- instance_ok ------------------------------------------------------------------------------
my $n = bless {}, 'Crawler::Notifications';
my $alert = sub { my @a; $a[Crawler::Notifications::aMNAME()] = shift; return \@a; };
is($n->instance_ok($cfg->{'241-387-a@x'}, $alert->('disk_mibhost-1')), 0, 'alerta de C: (no marcada): no se avisa');
is($n->instance_ok($cfg->{'241-387-a@x'}, $alert->('disk_mibhost-2')), 1, 'alerta de E: (marcada): se avisa');
is($n->instance_ok($cfg->{'500-12-a@x'}, $alert->('cpu_mibhost')), 1, 'metrica sin instancias: se avisa');
is($n->instance_ok($cfg->{'501-13-a@x'}, $alert->('lo_que_sea')), 1, 'fila sin nombre: todo el equipo');
is($n->instance_ok({ 'aviso'=>1 }, $alert->('x')), 1, 'sin filas leidas: como antes');

#--- notif_key ------------------------------------------------------------------------------
my $k1 = $n->notif_key('241-387-a@x', $alert->('disk_mibhost-1'));
my $k2 = $n->notif_key('241-387-a@x', $alert->('disk_mibhost-2'));
is($k1, '241-387-a@x-m-disk_mibhost-1', 'la marca: aviso, equipo, destino y metrica');
isnt($k1, $k2, 'dos metricas del mismo equipo, dos marcas');
is($n->notif_key('1-2-a@x', $alert->('if 3/1 eth')), '1-2-a@x-m-if_3_1_eth', 'la metrica, sin caracteres que no valgan en un fichero');

#--- manage_app_notifications (lectura del codigo) -----------------------------------------------
open(my $fh,'<',"$FindBin::Bin/../Crawler/Notifications.pm") or die; my $src = do { local $/; <$fh> }; close($fh);
my @ok = ($src =~ /if \(\(\$do_cause==1\) && \(! \$self->instance_ok\(\$CFG_POST->\{\$id\},\$a\)\)\) \{/g);
is(scalar(@ok), 2, 'el filtro por metrica, al generarse y al borrarse la alerta, solo en avisos de monitor');
is(scalar(() = $src =~ /set_app_notif_mark\(\$notif_dir,\$mk\)/g), 3, 'las tres marcas de CLR, por metrica');
is(scalar(() = $src =~ /set_app_notif_mark\(\$notif_dir,\$id\)/g), 0, 'ninguna marca de CLR por equipo');
is(scalar(() = $src =~ /my \$file_set = \(-f "\$notif_dir\/\$mk"\) \? "\$notif_dir\/\$mk" : "\$notif_dir\/\$id";/g), 3, 'los tres CLR: la marca por metrica, o la escrita antes');
like($src, qr/\$self->set_wsize_mark\(\$mk,\$a->\[aDATE\]\);/, 'la ventana, por metrica');
like($src, qr/my \$wk = \$self->wsize_mark_exists\(\$mk\) \? \$mk : \$id;/, 'la ventana al borrarse: por metrica, o la escrita antes');

done_testing();
