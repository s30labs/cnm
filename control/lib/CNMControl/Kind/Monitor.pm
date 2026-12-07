#####################################################################################################
# File: (CNMControl::Kind::Monitor.pm)
# Description:
#	Kind "monitor": a monitor of a subtype (alert_type), that a metric uses through its watch
#	(decisions of 5-dic-2026; cnm-docs, PROY-CNM-cnm-control-Diseno §3.14, D1 to D8).
#
#	{ "kind": "monitor",
#	  "subtype": "xagt_004018",                        SNMP cfg 1, 2 or 3; xagent cfg=1 and iptab=1;
#	                                                   or its description, also of a copy made in
#	                                                   the same state (metric-def, M3)
#	  "cause": "DNS lento",                            what the alert says; with the subtype, the
#	                                                   identity of the monitor (D2)
#	  "expr": { "red": "v1>3", "orange": "v1>1" },     one condition per severity (D1)
#	  "window": 300,                                   seconds (wsize); absent = not managed (0 when
#	                                                   it is created)
#	  "monitor": "s_xagt_004018-d5cc402f" }            optional: that monitor, to change its cause
#
#	Identity (D2, option C of 6-dic-2026): first the subtype and the cause, without case nor the
#	spaces at both ends; if no monitor of the subtype has that cause, the subtype and its
#	conditions (compared in canonical form, canon), and then its cause is changed: a threshold
#	is changed keeping the cause, and a cause keeping the thresholds. Only among the monitors
#	whose cause no other resource of the state names, and that no other one has taken. Changing
#	both at once is a new monitor, unless "monitor" says which one. A new
#	monitor is s_<subtype>-<md5(cause)[0:8]> (the cause as compared), the same in every
#	appliance; if that identifier is taken, md5(cause + "\0" + n) for n = 1, 2...: a computed
#	plan is always the same (saved plans compare it).
#	As the console stores it (custom_pro onm/mod_monitor_detalle.php:144-298, mod_Configure.sql
#	:1898-1899): the conditions in one text, by position (red:orange:yellow) when there is more
#	than one, and severity the gravest; mname and subtype, the subtype; type, its type; class and
#	apptype, copied from the subtype; and its documentation in tips (CNM-Info, :331), with the
#	same text (D7). A change rewrites cause, expr, severity and wsize; the identifier never.
#	Nothing is deleted (D3).
#	The engine evaluates the expression with a Perl eval (crawler/bin/Crawler.pm:2631; 4.155 in
#	REG-CNM-Seguridad): only a closed grammar is accepted here (D5, expr_error).
#	A change to a monitor of a product subtype (custom=0) is undone by an update of its plugin
#	(update/db/DB-Scheme-Lib.php:1443-1460): a warning (D3).
#	diff() leaves in $ctx->{mon_plan} the monitor of each subtype and cause of the state, so
#	that the watch of a metric can name a monitor by its cause (D6, CNMControl::Kind::Metric),
#	with its conditions: the severities that a response to alerts can take (A4,
#	CNMControl::Kind::AlertResponse).
#	validate, key and diff are pure; read and apply use $ctx->{dbh}.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::Monitor;
$VERSION='0.4';
use strict;
use Digest::MD5 qw(md5_hex);
use CNMControl::Kind::Metric;

my %KEYS = map { $_=>1 } qw(kind subtype cause expr window monitor);
my %SEV  = (red=>1, orange=>2, yellow=>3);
my %SEVTEXT = (1=>'roja', 2=>'naranja', 3=>'amarilla');
my $MAXEXPR = 120;		# per severity, as the console (shtml/mod_snmp_monitor.shtml:42)
my $MAXVAR  = 25;		# the engine replaces v1 to v25 (Crawler.pm:2574)

sub order { return 25; }		# after the devices, before the metrics that use them

sub ncause { my $c=shift; $c='' if (! defined $c); $c =~ s/^\s+|\s+$//g; return lc $c; }
sub key   { my ($c,$r)=@_; return lc($r->{subtype}).'|'.ncause($r->{cause}); }
sub label { my ($c,$r)=@_; return "$r->{subtype} '$r->{cause}'"; }

#----------------------------------------------------------------------------
# expr_error($text) -> ('', \@vars) or ($error): the closed grammar (D5)
#   or    := and (('||' | 'or') and)*
#   and   := cmp (('&&' | 'and') cmp)*
#   cmp   := sum (('<' | '<=' | '>' | '>=' | '=' | '==' | '!=' | '<>') sum)?
#   sum   := term (('+' | '-') term)*
#   term  := unary (('*' | '/') unary)*
#   unary := '-' unary | primary
#   primary := number | v1..v25 | '(' or ')'
#----------------------------------------------------------------------------
sub _tokens {
my ($t)=@_;
	my @tok=(); my %vars=();
	pos($t)=0;
	while (pos($t) < length($t)) {
		if ($t =~ /\G\s+/gc) { next; }
		elsif ($t =~ /\G[vV](\d+)/gc) {
			my $n=$1; return (undef, "v$n: solo v1 a v$MAXVAR") if (($n < 1) || ($n > $MAXVAR));
			push @tok, ['n', "v$n"]; $vars{$n}=1;
		}
		elsif ($t =~ /\G(\d+(?:\.\d+)?)/gc) { push @tok, ['n', $1]; }
		elsif ($t =~ /\G(<=|>=|==|!=|<>|<|>|=)/gc) { push @tok, ['c', $1]; }
		elsif ($t =~ /\G(&&|and\b)/gci) { push @tok, ['and', $1]; }
		elsif ($t =~ /\G(\|\||or\b)/gci) { push @tok, ['or', $1]; }
		elsif ($t =~ /\G([-+*\/()])/gc) { push @tok, [$1, $1]; }
		else {
			my $p = pos($t); my $ch = substr($t,$p,1);
			return (undef, "'$ch' no esta admitido (posicion ".($p+1)."): solo v1 a v$MAXVAR, numeros, + - * /, comparaciones, and, or, && , || y parentesis");
		}
	}
	return (\@tok, undef, \%vars);
}

sub expr_error {
my ($t)=@_;
	return ('vacia') if ((! defined $t) || ($t =~ /^\s*$/));
	return ("de mas de $MAXEXPR caracteres") if (length($t) > $MAXEXPR);
	my ($tk,$te,$vr) = _tokens($t);
	return ($te) if ($te);
	my @tok=@$tk; my %vars=%$vr;
	my $i=0; my $e;
	my ($or,$and,$cmp,$sum,$term,$unary,$prim);
	my $peek = sub { return ($i < @tok) ? $tok[$i][0] : ''; };
	$prim = sub {
		my $k = $peek->();
		if ($k eq 'n') { $i++; return 1; }
		if ($k eq '(') { $i++; return 0 if (! $or->()); if ($peek->() ne ')') { $e = 'falta un parentesis de cierre'; return 0; } $i++; return 1; }
		$e = ($i < @tok) ? "falta un valor antes de '$tok[$i][1]'" : 'termina sin completar';
		return 0;
	};
	$unary = sub { if ($peek->() eq '-') { $i++; return $unary->(); } return $prim->(); };
	$term  = sub { return 0 if (! $unary->()); while ($peek->() =~ /^[*\/]$/) { $i++; return 0 if (! $unary->()); } return 1; };
	$sum   = sub { return 0 if (! $term->());  while ($peek->() =~ /^[-+]$/)  { $i++; return 0 if (! $term->()); } return 1; };
	$cmp   = sub { return 0 if (! $sum->()); if ($peek->() eq 'c') { $i++; return 0 if (! $sum->()); } return 1; };
	$and   = sub { return 0 if (! $cmp->()); while ($peek->() eq 'and') { $i++; return 0 if (! $cmp->()); } return 1; };
	$or    = sub { return 0 if (! $and->()); while ($peek->() eq 'or')  { $i++; return 0 if (! $and->()); } return 1; };
	return ($e) if (! $or->());
	return ("sobra '$tok[$i][1]'") if ($i < @tok);
	return ('', [ sort { $a <=> $b } keys %vars ]);
}

#----------------------------------------------------------------------------
# db_expr(\%by_sev) -> ($expr, $severity): as the console stores it. One condition: that one,
# with its severity. More than one: the three positions, joined by ':' (an empty one stays
# empty, mod_monitor_detalle.php:164-184), and the gravest severity
#----------------------------------------------------------------------------
sub db_expr {
my ($e)=@_;
	# The severity, a number: it comes from a hash key, a text (and so it is written in JSON
	# by some versions of Perl, as Debian 11)
	my @s = sort { $a <=> $b } keys %$e;
	return ($e->{$s[0]}, $s[0]+0) if (@s == 1);
	return (join(':', map { defined $e->{$_} ? $e->{$_} : '' } (1..3)), $s[0]+0);
}

# parse_db($expr,$severity) -> \%by_sev: how the engine reads it (Crawler.pm:2388-2398)
sub parse_db {
my ($x,$sev)=@_;
	my %e=();
	$x = '' if (! defined $x);
	if ($x =~ /:/) { my $s=1; foreach my $p (split(/:/,$x,-1)) { (my $q=$p) =~ s/^\s+|\s+$//g; $e{$s}=$q if ($q ne ''); $s++; } }
	else { (my $q=$x) =~ s/^\s+|\s+$//g; $e{(defined $sev && $sev ne '') ? $sev : 1}=$q if ($q ne ''); }
	return \%e;
}

#----------------------------------------------------------------------------
# canon($text): one condition in canonical form, to compare: without spaces nor case, and with
# the forms that the engine takes as the same (Crawler.pm:2607-2609) written in one way:
# '=' and '==', '<>' and '!=', 'and' and '&&', 'or' and '||'; a number, as a number (1.0 = 1).
# Parentheses count as written: (v1>1) and v1>1 are different conditions here.
# A text out of the grammar (one already in the database): without spaces nor case
#----------------------------------------------------------------------------
sub canon {
my ($t)=@_;
	$t = '' if (! defined $t);
	my ($tok) = _tokens($t);
	return lc($t =~ s/\s+//gr) if (! $tok);
	my %c = ('='=>'==', '<>'=>'!=');
	return join('', map { ($_->[0] eq 'c') ? ($c{$_->[1]} // $_->[1]) : ($_->[0] eq 'and') ? '&&' : ($_->[0] eq 'or') ? '||'
								 : (($_->[0] eq 'n') && ($_->[1] =~ /^\d/)) ? $_->[1]+0 : $_->[1] } @$tok);
}
# The same conditions, severity by severity
sub _same_expr { my ($a,$b)=@_; my $f = sub { my $h=shift; join("\0", map { "$_=".canon($h->{$_}) } sort keys %$h); }; return $f->($a) eq $f->($b); }

sub expr_text { my $e=shift; return join(', ', map { "$SEVTEXT{$_} $e->{$_}" } sort { $a <=> $b } keys %$e); }

#----------------------------------------------------------------------------
# tip_text($descr,$items,\%by_sev): the documentation that the console writes in tips, with its
# same text (mod_monitor_detalle.php:300-322): v1..v8 replaced by the names of the items (the
# items of the subtype separated by '|', without the empty ones: mod_snmp_monitor.php:130-140)
#----------------------------------------------------------------------------
sub _items { my $i=shift; return grep { $_ ne '' } split(/\|/, (defined $i ? $i : ''), -1); }
sub _h { my $s=shift; $s='' if (! defined $s); $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; $s =~ s/"/&quot;/g; $s =~ s/'/&#039;/g; return $s; }
sub tip_text {
my ($descr,$items,$e)=@_;
	my @it = _items($items);
	my $fmt = sub { my $x=shift; for my $n (1..8) { my $r = defined $it[$n-1] ? $it[$n-1] : ''; $x =~ s/[Vv]$n/$r/g; } return $x; };
	my @s = sort { $a <=> $b } keys %$e;
	$descr = '' if (! defined $descr);
	if (@s > 1) {
		my $t = "Monitor para la metrica \"$descr\" que genera una alerta con las siguientes severidades:\n";
		$t .= "- ".uc($SEVTEXT{$_})." cuando se cumple la expresión "._h($e->{$_})." que equivale a <strong>".$fmt->(_h($e->{$_}))."</strong>\n" foreach (@s);
		return $t;
	}
	my ($x,$sev) = db_expr($e);
	return "Monitor para la metrica \"$descr\" que genera una alerta de severidad ".uc($SEVTEXT{$sev})." cuando se cumple la siguiente expresión ("._h($x).") que equivale a:<br><strong>"._h($fmt->($x))."</strong>";
}

sub validate {
my ($c,$r)=@_;
	foreach my $k (keys %$r) { return (undef,"clave desconocida '$k'") if (! $KEYS{$k}); }
	return (undef,'falta "subtype"') if ((! defined $r->{subtype}) || ref($r->{subtype}) || ($r->{subtype} eq ''));
	return (undef,"subtipo no valido '$r->{subtype}'") if ((length($r->{subtype}) > 255) || ($r->{subtype} =~ /[\x00-\x1f]/) || ($r->{subtype} =~ /^\s|\s$/));
	return (undef,'falta "cause"') if ((! defined $r->{cause}) || ref($r->{cause}) || (ncause($r->{cause}) eq ''));
	(my $cause = $r->{cause}) =~ s/^\s+|\s+$//g;
	return (undef,'cause de mas de 255 caracteres') if (length($cause) > 255);
	return (undef,'cause con caracteres de control') if ($cause =~ /[\x00-\x1f]/);
	my %n = (kind=>'monitor', subtype=>$r->{subtype}, cause=>$cause);
	return (undef,'falta "expr": {"red": ..., "orange": ..., "yellow": ...}') if (ref($r->{expr}) ne 'HASH');
	my %e=();
	foreach my $k (sort keys %{$r->{expr}}) {
		return (undef,"expr: clave desconocida '$k' (red, orange o yellow)") if (! $SEV{$k});
		my $v = $r->{expr}{$k};
		next if ((! defined $v) || ($v eq ''));
		return (undef,"expr.$k tiene que ser texto") if (ref($v));
		(my $t = $v) =~ s/^\s+|\s+$//g;
		my ($err) = expr_error($t);
		return (undef,"expr.$k '$t': $err") if ($err);
		$e{$SEV{$k}} = $t;
	}
	return (undef,'expr sin ninguna condicion') if (! %e);
	$n{expr}=\%e;
	if (defined $r->{window}) {
		return (undef,'window: segundos, un entero de 0 a 604800') if (ref($r->{window}) || ($r->{window} !~ /^\d+$/) || ($r->{window} > 604800));
		$n{window} = $r->{window}+0;
	}
	if (defined $r->{monitor}) {
		return (undef,"monitor no valido '$r->{monitor}'") if (ref($r->{monitor}) || ($r->{monitor} !~ /^[\w\-.=]{1,50}$/));
		$n{monitor}=$r->{monitor};
	}
	return (\%n, undef);
}

# The identifiers that a new monitor can take, in order (D2)
sub candidates { my ($sub,$cause)=@_; my $c=ncause($cause); return map { "s_$sub-".substr(md5_hex($_ ? "$c\0$_" : $c),0,8) } (0..5); }

sub _in { my $n=shift; return join(',', ('?') x $n); }

sub read {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh};
	my $cat = CNMControl::Kind::Metric->catalog($ctx);
	# The subtype as written: an identifier or a description (M3), from the text written every time
	foreach my $r (@$rs) {
		$r->{_sub0} = $r->{subtype} if (! defined $r->{_sub0});
		my ($s,$e) = CNMControl::Kind::MetricDef::resolve_subtype($ctx, $r->{_sub0});
		if ($e) { $r->{_suberr}=$e; $r->{subtype}=$r->{_sub0}; } else { delete $r->{_suberr}; $r->{subtype}=$s; }
	}
	my %subs = map { $_->{subtype}=>1 } @$rs; my @s = sort keys %subs;
	# What the console copies from the subtype, and its documentation
	my %info = %{ $ctx->{mdef_info} || {} };		# the copies of this state (metric-def)
	my @ss = grep { $cat->{$_} && ($cat->{$_}{type} eq 'snmp') } @s;
	my @sx = grep { $cat->{$_} && ($cat->{$_}{type} eq 'xagent') } @s;
	$info{$_->{subtype}}=$_ foreach (@{ @ss ? $dbh->selectall_arrayref("SELECT subtype,class,apptype,items,descr,custom FROM cfg_monitor_snmp WHERE subtype IN ("._in(scalar @ss).")", { Slice=>{} }, @ss) : [] });
	$info{$_->{subtype}}=$_ foreach (@{ @sx ? $dbh->selectall_arrayref("SELECT subtype,class,apptype,items,description AS descr,custom FROM cfg_monitor_agent WHERE subtype IN ("._in(scalar @sx).")", { Slice=>{} }, @sx) : [] });
	# The monitors of those subtypes, and the ones named by their identifier
	my %rows=();
	$rows{$_->{monitor}}=$_ foreach (@{ $dbh->selectall_arrayref("SELECT monitor,cause,expr,severity,wsize,mname FROM alert_type WHERE mname IN ("._in(scalar @s).")", { Slice=>{} }, @s) });
	my @ids = sort grep { ! $rows{$_} } map { $_->{monitor} } grep { defined $_->{monitor} } @$rs;
	$rows{$_->{monitor}}=$_ foreach (@{ @ids ? $dbh->selectall_arrayref("SELECT monitor,cause,expr,severity,wsize,mname FROM alert_type WHERE monitor IN ("._in(scalar @ids).")", { Slice=>{} }, @ids) : [] });
	# The identifiers that a new one could take: are they in use (by any monitor)?
	my @cand = sort keys %{{ map { $_=>1 } map { candidates($_->{subtype},$_->{cause}) } @$rs }};
	my %taken = map { $_=>1 } keys %rows;
	$taken{$_->[0]}=1 foreach (@{ @cand ? $dbh->selectall_arrayref("SELECT monitor FROM alert_type WHERE monitor IN ("._in(scalar @cand).")", undef, @cand) : [] });
	# How many metrics and devices use each one (the reach of a change, D3)
	my @mon = sort keys %rows; my %use=();
	$use{$_->[0]} = [ $_->[1], $_->[2] ] foreach (@{ @mon ? $dbh->selectall_arrayref("SELECT watch,COUNT(*),COUNT(DISTINCT id_dev) FROM metrics WHERE watch IN ("._in(scalar @mon).") GROUP BY watch", undef, @mon) : [] });
	my %by=(); push @{$by{lc $_->{mname}}{ncause($_->{cause})}}, $_ foreach (values %rows);
	# The causes that the resources of the state name, per subtype: a monitor of one of them is
	# not taken by its conditions by another resource
	my %decl=(); $decl{lc $_->{subtype}}{ncause($_->{cause})}=1 foreach (@$rs);
	my %cur=();
	foreach my $r (@$rs) {
		$cur{$c->key($r)} = { cat=>$cat->{$r->{subtype}}, info=>$info{$r->{subtype}}, rows=>\%rows, by=>$by{lc $r->{subtype}} || {}, taken=>\%taken, use=>\%use,
									 declared=>$decl{lc $r->{subtype}} || {} };
	}
	return \%cur;
}

sub diff {
my ($c,$r,$cur,$ctx)=@_;
my (@acc,@err,@warn);
	my $cat = $cur->{cat}; my $sub = $r->{subtype};
	return ([], [ $r->{_suberr} ], []) if ($r->{_suberr});
	if (! $cat) { push @err, "subtipo '$sub' no existe en el repositorio (cnm-control list subtypes)"; }
	elsif ($cat->{type} eq 'latency') { push @err, "monitores de latencia: no (es un camino obsoleto); solo SNMP y xagent"; }
	elsif ($cat->{type} eq 'snmp') { push @err, "subtipo SNMP que no se provisiona (cfg=$cat->{cfg})" if (($cat->{cfg} != 1) && ($cat->{cfg} != 2) && ($cat->{cfg} != 3)); }
	elsif ($cat->{type} eq 'xagent') {
		if ((! defined $cat->{iptab}) || ($cat->{iptab} != 1)) { push @err, "subtipo xagent que no se asocia a dispositivos (iptab=".($cat->{iptab} // '')."): cnm-control no lo provisiona"; }
		elsif ((! defined $cat->{cfg}) || ($cat->{cfg} != 1)) { push @err, "subtipo xagent con cfg=".($cat->{cfg} // '').": cnm-control solo provisiona cfg=1"; }
	}
	my $info = $cur->{info} || {};
	# The values of the subtype: v1..vN (items, separated by '|')
	my @items = _items($info->{items});
	if (@items) {
		foreach my $s (sort keys %{$r->{expr}}) {
			my (undef,$v) = expr_error($r->{expr}{$s});
			my @over = grep { $_ > @items } @$v;
			push @err, "expr ($SEVTEXT{$s}) usa v$over[-1] y el subtipo da ".scalar(@items)." valores (".join(', ', map { 'v'.($_+1)."=$items[$_]" } 0..$#items).")" if (@over);
		}
	}
	# The engine replaces v1 before v10..v19, and v2 before v20..v25, also inside them, when the
	# expression has both (Crawler.pm:2574-2582)
	foreach my $s (sort keys %{$r->{expr}}) {
		my (undef,$v) = expr_error($r->{expr}{$s});
		my %u = map { $_=>1 } @$v;
		my @bad = grep { ($_ >= 10) && $u{int($_/10)} } @$v;
		push @warn, "expr ($SEVTEXT{$s}) usa v".int($bad[0]/10)." y v$bad[0]: el motor sustituye v".int($bad[0]/10)." tambien dentro de v$bad[0] y la condicion no se evalua bien" if (@bad);
	}
	# Which monitor (D2): the one named by its identifier; or the one of this cause; or, if none
	# has it, the one of these conditions, whose cause changes
	my $row; my $bycond;
	if (defined $r->{monitor}) {
		$row = $cur->{rows}{$r->{monitor}};
		if (! $row) { push @err, "el monitor '$r->{monitor}' no existe"; }
		elsif (lc($row->{mname}) ne lc($sub)) { push @err, "el monitor '$r->{monitor}' es de la metrica '$row->{mname}', no de '$sub'"; }
		else {
			my $o = $cur->{by}{ncause($r->{cause})} || [];
			my @other = grep { $_->{monitor} ne $r->{monitor} } @$o;
			push @err, "ya hay otro monitor de $sub con la causa '$r->{cause}' (".join(', ', map { $_->{monitor} } @other).")" if (@other);
		}
	}
	else {
		my $m = $cur->{by}{ncause($r->{cause})} || [];
		if (@$m > 1) { push @err, scalar(@$m)." monitores de $sub con la causa '$r->{cause}' (".join(', ', sort map { $_->{monitor} } @$m)."): decir cual con \"monitor\""; }
		elsif (@$m) { $row = $m->[0]; }
		else {
			my @same = sort { $a->{monitor} cmp $b->{monitor} }
						  grep { (! $cur->{declared}{ncause($_->{cause})}) && (! $ctx->{mon_got}{$_->{monitor}}) && _same_expr(parse_db($_->{expr},$_->{severity}), $r->{expr}) }
						  map { @$_ } values %{$cur->{by}};
			if (@same > 1) { push @err, scalar(@same)." monitores de $sub con esas condiciones y ninguno con la causa '$r->{cause}' (".join(', ', map { "$_->{monitor} '$_->{cause}'" } @same)."): decir a cual se le cambia la causa con \"monitor\""; }
			elsif (@same) { $row = $same[0]; $bycond = 1; }
		}
	}
	return ([],\@err,\@warn) if (@err);
	my $ref = "$sub '$r->{cause}'";
	my $ws = defined $r->{window} ? $r->{window} : 0;
	my ($x,$sev) = db_expr($r->{expr});
	my $doc = { descr=>$info->{descr}, items=>$info->{items} };
	if (! $row) {
		my ($id) = grep { (! $cur->{taken}{$_}) && (! $ctx->{mon_ids}{$_}) } candidates($sub,$r->{cause});
		if (! $id) { return ([], [ "no queda ningun identificador libre para el monitor" ], \@warn); }
		$ctx->{mon_ids}{$id}=1;
		$ctx->{mon_plan}{lc $sub}{ncause($r->{cause})} = { id=>$id, cause=>$r->{cause}, expr=>$r->{expr} };
		push @acc, { kind=>'monitor', op=>'create', ref=>$ref, id=>$id, subtype=>$sub, type=>$cat->{type}, cause=>$r->{cause}, expr=>$x, severity=>$sev,
						 wsize=>$ws, class=>$info->{class}, apptype=>$info->{apptype}, tip=>tip_text($doc->{descr},$doc->{items},$r->{expr}),
						 text=>"$ref: crear $id (".expr_text($r->{expr}).($ws ? ", ventana $ws s" : '').")" };
		return (\@acc,[],\@warn);
	}
	my $id = $row->{monitor};
	$ctx->{mon_got}{$id}=1;
	$ctx->{mon_plan}{lc $sub}{ncause($r->{cause})} = { id=>$id, cause=>$r->{cause}, expr=>$r->{expr} };
	my $old = parse_db($row->{expr},$row->{severity});
	my %set=(); my @what=();
	if ((defined $r->{monitor} || $bycond) && ($row->{cause} ne $r->{cause})) { $set{cause}=$r->{cause}; push @what, "causa '$row->{cause}' -> '$r->{cause}'".($bycond ? ' (tiene las mismas condiciones)' : ''); }
	if (! _same_expr($old,$r->{expr})) { @set{qw(expr severity)}=($x,$sev); push @what, "condiciones (".expr_text($old).") -> (".expr_text($r->{expr}).")"; }
	if (defined $r->{window} && ("".($row->{wsize} // 0) ne "$r->{window}")) { $set{wsize}=$r->{window}; push @what, "ventana ".($row->{wsize} // 0)." s -> $r->{window} s"; }
	return ([],[],\@warn) if (! %set);
	my ($nm,$nd) = @{ $cur->{use}{$id} || [0,0] };
	my $cause = exists $set{cause} ? $set{cause} : $row->{cause};
	my $e = exists $set{expr} ? $r->{expr} : $old;
	push @acc, { kind=>'monitor', op=>'update', ref=>$ref, id=>$id, subtype=>$sub, set=>\%set,
					 before=>{ cause=>$row->{cause}, expr=>$row->{expr}, severity=>$row->{severity}, wsize=>$row->{wsize} },
					 tip=>tip_text($doc->{descr},$doc->{items},$e),
					 text=>"$ref ($id): ".join('; ', @what)." (afecta a $nm metricas de $nd dispositivos)" };
	push @warn, "$id es de un subtipo del producto (custom=0): al actualizar su plugin, el monitor vuelve a como venia" if (defined $info->{custom} && ("$info->{custom}" eq '0'));
	return (\@acc,[],\@warn);
}

#----------------------------------------------------------------------------
# apply: one transaction. A monitor that someone created with that identifier since the plan
# is not overwritten: an error, and nothing is written
#----------------------------------------------------------------------------
sub apply {
my ($c,$ctx,$acc)=@_;
	my $dbh=$ctx->{dbh};
	my @err=();
	eval {
		$dbh->begin_work();
		foreach my $x (@$acc) {
			if ($x->{op} eq 'create') {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM alert_type WHERE monitor=?", undef, $x->{id});
				die "$x->{ref}: el monitor $x->{id} ya existe (creado despues del plan): volver a calcular el plan\n" if ($n);
				$dbh->do("INSERT INTO alert_type (cause,monitor,expr,severity,mname,type,subtype,wsize,class,apptype) VALUES (?,?,?,?,?,?,?,?,?,?)", undef,
							$x->{cause}, $x->{id}, $x->{expr}, $x->{severity}, $x->{subtype}, $x->{type}, $x->{subtype}, $x->{wsize}, $x->{class}, $x->{apptype});
			}
			else {
				my @c = sort keys %{$x->{set}};
				$dbh->do("UPDATE alert_type SET ".join(',', map { "$_=?" } @c)." WHERE monitor=?", undef, (map { $x->{set}{$_} } @c), $x->{id});
			}
			# Its documentation, as the console (cnm_cfg_tips_store_create_update, mod_Configure.sql:2516)
			$dbh->do("INSERT INTO tips (descr,id_ref,tip_type,date,name,tip_class) VALUES (?,?,'id_alert_type',?,'CNM-Info',1) ON DUPLICATE KEY UPDATE descr=VALUES(descr),date=VALUES(date)", undef,
						$x->{tip}, $x->{id}, ($ctx->{now} || time()));
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; push @err, "monitores (deshecho): $e"; }
	return \@err;
}

1;
