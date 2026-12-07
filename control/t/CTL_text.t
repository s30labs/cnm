#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the text in and out of cnm-control in UTF-8 (0053, CNMControl::Text): the screen,
# the files it writes, the queue and the saved plans, with a 'ñ' (in Latin-1, one byte) and a
# '€' (over 255). Before 0053 a 'ñ' went out as the byte F1 (measured in cnm-11-8-test,
# 7-dic-2026: an export that cnm-control could not read again).
#
#   cd /opt/cnm/control && perl t/CTL_text.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Text qw(utf8_io raw_io json_text json_bytes decode_bytes);
use CNMControl::Profile qw(read_file);
use CNMControl::Queue qw(save_job load_job write_result read_result);
use CNMControl::SavedPlan qw(input_hash plan_hash save_plan load_plan);

my $N = "Aviso de prueba \x{f1}";			# 'ñ'
my $E = "Coste \x{20ac} \x{2013} fin";		# '€' and '–'
my $dir = tempdir(CLEANUP=>1);

#--- CNMControl::Text ---------------------------------------------------------------
is(decode_bytes("a\xc3\xb1b"), "a\x{f1}b", 'decode_bytes: UTF-8 a caracteres');
is(decode_bytes("a\xf1b"), "a\x{f1}b", 'decode_bytes: Latin-1 (lo que se escribia antes de 0053), cada byte su caracter');
is(decode_bytes("\xe2\x82\xac"), "\x{20ac}", 'decode_bytes: un caracter de mas de 255');
is(decode_bytes($E), $E, 'decode_bytes: lo que ya son caracteres no se toca');
is(decode_bytes(undef), undef, 'decode_bytes: nada');
{ my $x = "\x{c3}\x{b1}"; utf8::upgrade($x); is(decode_bytes($x), "\x{c3}\x{b1}", 'decode_bytes: unos caracteres que parecen UTF-8 no se decodifican otra vez'); }
like(unpack('H*', json_bytes({ n=>$N, e=>$E })), qr/c3b1.*e282ac|e282ac.*c3b1/, 'json_bytes: en UTF-8');
ok(! utf8::is_utf8(json_bytes({ n=>$N })), 'json_bytes: bytes');
is(JSON->new->decode(json_text({ n=>$E }))->{n}, $E, 'json_text: caracteres');
{
	open(my $fh, '>', "$dir/io.txt") or die;
	utf8_io($fh); utf8_io($fh);
	is(scalar(grep { /^encoding/ } PerlIO::get_layers($fh)), 1, 'utf8_io dos veces: una sola capa de codificacion');
	print $fh $N; raw_io($fh);
	is(scalar(grep { /^encoding/ } PerlIO::get_layers($fh)), 0, 'raw_io: sin codificacion');
	close($fh);
	open($fh, '<:raw', "$dir/io.txt") or die; my $b = do { local $/; <$fh> }; close($fh);
	is(unpack('H*', substr($b,-2)), 'c3b1', 'utf8_io: la ñ, en UTF-8');
}

#--- The queue: a job and its result ---------------------------------------------------
{
	my $j = { format=>'cnm-control-job', version=>1, id=>'20261207-200000-abcdef', tool_version=>'0.27', host=>'h', cid=>'default', created=>1,
				 origin=>"/tmp/$N.json", state=>{ version=>1, resources=>[ { kind=>'alert-response', name=>$N, monitor=>$E } ] } };
	my $w = ''; local $SIG{__WARN__} = sub { $w .= $_[0] };
	is(save_job($dir,$j), '', 'cola: se guarda un trabajo con ñ y €');
	is($w, '', 'cola: sin avisos de Perl (Wide character)');
	my ($l,$e) = load_job($dir,$j->{id});
	is_deeply([ $e, $l->{state}{resources}[0]{name}, $l->{state}{resources}[0]{monitor}, $l->{origin} ], [ '', $N, $E, "/tmp/$N.json" ], 'cola: se lee igual');
	open(my $fh,'<:raw',"$dir/$j->{id}.json") or die; my $b = do { local $/; <$fh> }; close($fh);
	my $u = $b; ok(utf8::decode($u), 'cola: el fichero es UTF-8');
	# A job written before 0053 (Latin-1: the ñ, one byte)
	my $old = JSON->new->canonical(1)->encode({ %$j, id=>'20261207-200000-aaaaaa', state=>{ version=>1, resources=>[ { kind=>'alert-response', name=>$N, monitor=>'m' } ] } });
	utf8::downgrade($old);
	open($fh,'>:raw',"$dir/20261207-200000-aaaaaa.json") or die; print $fh $old; close($fh);
	($l,$e) = load_job($dir,'20261207-200000-aaaaaa');
	is($l->{state}{resources}[0]{name}, $N, 'cola: un trabajo de antes de 0053 (Latin-1) se sigue leyendo');
	is(write_result($dir,$j->{id},1,"ERROR: $E"), '', 'cola: el resultado con €');
	is_deeply([ read_result($dir,$j->{id}) ], [ 1, "ERROR: $E" ], 'cola: el resultado se lee igual');
}

#--- Saved plans ----------------------------------------------------------------------
{
	my $st = { version=>1, resources=>[ { kind=>'alert-response', name=>$E, monitor=>'m' } ] };
	my $h = eval { input_hash($st) };
	ok(defined $h && ($h =~ /^[0-9a-f]{64}$/), 'plan guardado: la huella de una entrada con € (antes, sha256_hex moria)') or diag($@);
	ok(defined eval { plan_hash([ { kind=>'x', op=>'y', text=>$E } ], [ $N ]) }, 'plan guardado: la huella de unas acciones con € y ñ');
	my $rec = { format=>'cnm-control-plan', version=>1, id=>'20261207-200100-abcdef', tool_version=>'0.27', host=>'h', cid=>'default', created=>1, expires=>2,
					input_hash=>$h, plan_hash=>'x', actions=>[ { kind=>'alert-response', op=>'create', text=>"$N $E" } ] };
	my ($f,$e) = save_plan($dir,$rec);
	is($e, '', 'plan guardado: se escribe');
	my ($r,$e2) = load_plan($dir,$rec->{id});
	is_deeply([ $e2, $r->{actions}[0]{text} ], [ '', "$N $E" ], 'plan guardado: se lee igual');
	my ($f2) = save_plan($dir, { %$rec, id=>'20261207-200100-bbbbbb', actions=>[ { kind=>'x', op=>'y', text=>$N } ] });
	open(my $fh,'<:raw',$f2) or die; my $b = do { local $/; <$fh> }; close($fh);
	ok((index($b,"\xc3\xb1") >= 0) && utf8::decode($b), 'plan guardado con solo una ñ: el fichero es UTF-8 (antes, el byte F1)');
}

#--- The program: the screen and the files -------------------------------------------------
my $bin = "$FindBin::Bin/../bin/cnm-control";
my $crawler = -d '/opt/crawler/bin' ? '/opt/crawler/bin' : "$FindBin::Bin/../../crawler/bin";
my $perl = "$^X -I$FindBin::Bin/../lib -I$crawler";
{
	my $st = { version=>1, resources=>[ { kind=>'alert-response', name=>$N, monitor=>$E, transports=>['NOC'] } ] };
	open(my $fh,'>:raw',"$dir/st.json") or die; print $fh json_bytes($st,1); close($fh);
	my $out = `$perl $bin expand -f $dir/st.json 2>$dir/err.txt`;
	is($? >> 8, 0, 'expand: rc=0');
	my $u = $out; ok(utf8::decode($u), 'expand: la pantalla, en UTF-8 (antes, la ñ salia como el byte F1)');
	my $d = eval { JSON->new->decode($u) };
	is_deeply($d, $st, 'expand: lo que sale es lo que entro');
	open($fh,'<',"$dir/err.txt"); my $err = do { local $/; <$fh> }; close($fh);
	unlike($err, qr/Wide character/, 'expand: sin avisos de Perl (Wide character)');
	# Only a 'ñ' (no character over 255): it is the case of cnm-11-8-test, 7-dic-2026
	my $st1 = { version=>1, resources=>[ { kind=>'alert-response', name=>$N, monitor=>'m' } ] };
	open($fh,'>:raw',"$dir/st1.json") or die; print $fh json_bytes($st1,1); close($fh);
	$out = `$perl $bin expand -f $dir/st1.json 2>/dev/null`;
	$u = $out; ok(utf8::decode($u) && (index($out,"\xc3\xb1") >= 0), 'expand con solo una ñ: en UTF-8 (antes, el byte F1)');
	is_deeply(eval { JSON->new->decode($u) }, $st1, 'expand con solo una ñ: lo que sale es lo que entro');
	# A message with an argument with 'ñ': the arguments are decoded, and not encoded twice
	my $bad = "$dir/no-existe-\xc3\xb1.json";
	my $e = `$perl $bin plan -f $bad 2>&1`;
	like(unpack('H*',$e), qr/2f6e6f2d6578697374652dc3b12e6a736f6e/, 'mensaje con un argumento con ñ: en UTF-8, una sola vez');
}
{
	# Every file that cnm-control writes with a handle $fh is UTF-8 (export, new profile,
	# plan.json, result.json): static check of bin/cnm-control
	open(my $fh,'<',$bin) or die; my $src = do { local $/; <$fh> }; close($fh);
	my @w = ($src =~ /(open\(my \$fh,'>[^']*'[^)]*\))/g);
	ok(scalar(@w) >= 2, 'los ficheros que escribe el programa');
	is_deeply([ grep { ! /:encoding\(UTF-8\)/ } @w ], [], 'todos con :encoding(UTF-8)');
	like($src, qr/utf8_io\(\);\nmy \@ARGS = map \{ decode_bytes\(\$_\) \} \@ARGV;/, 'la pantalla en UTF-8 y los argumentos decodificados, al arrancar');
	like($src, qr/open\(STDOUT,'>>',"\$run\/engine\.log"\); open\(STDERR,'>>',"\$run\/engine\.log"\); raw_io\(\);/, 'engine.log como antes de 0053');
	like($src, qr/open\(STDOUT,'>&',\$out_orig\); open\(STDERR,'>&',\$err_orig\); utf8_io\(\);/, 'despues del motor, la pantalla otra vez en UTF-8');
	like($src, qr/open\(STDERR,'>&',\\\*STDOUT\); utf8_io\(\);/, 'run-job: su salida en UTF-8');
	like($src, qr/open\(my \$fh,'<:raw',\$f\)\) \{ my \$t = do \{ local \$\/; <\$fh> \}; close\(\$fh\); print decode_bytes\(\$t\)/, 'status y --wait: la salida del trabajo se decodifica (no se codifica dos veces)');
	like($src, qr/JSON->new->decode\(decode_bytes\(\$t\)\) \} \|\| \{\};/, 'list plans: tambien los planes de antes de 0053');
}

done_testing();
