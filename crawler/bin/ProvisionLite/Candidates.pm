#####################################################################################################
# Fichero: (ProvisionLite::Candidates.pm)
# Descripcion:
#	Fase 1 del asistente: deteccion por familia (cnm-docs, PROY-CNM-Metricas-Nuevas-Plan 4.5,
#	diseno D1 a D4 aprobado por la direccion el 21-dic-2026).
#
#	D1. Una familia de metricas de agente se apunta con un parametro en su myrange cuyo valor es
#	    $cnm.candidatas (por ejemplo [-l;Candidatas;$cnm.candidatas;0]). Las demas siguen igual:
#	    su _check nunca recibe una opcion que no conoce.
#	D2. El motor escribe en un fichero las metricas candidatas (subtipo y parametros que no son
#	    secretos) y pasa su ruta en ese parametro. El _check de la familia devuelve la puerta en
#	    la primera linea, como siempre, y en las siguientes los subtipos que aplican al equipo:
#	    la clave de cada metrica la resuelve la familia, no el motor.
#	D3. Candidatas: las metricas cfg 1 del myrange de la familia y las copias (myrange vacio, cfg 1)
#	    que usan el mismo script. Las cfg 2 del myrange siguen el camino de siempre.
#	D4. Una candidata sale marcada (include 1) si lo esta en su definicion o si ya se usa en la
#	    instalacion.
#
#	Funciones puras: no leen ni escriben la base. Las llama ProvisionLite.pm (get_check_vectors y
#	prov_device_app_metrics_xagent).
# Set Tab=3
#####################################################################################################
package ProvisionLite::Candidates;
$VERSION='1.00';
use strict;
require Exporter;
our @ISA = qw(Exporter);
our @EXPORT_OK = qw(TOKEN wants_candidates candidate_line candidates_text set_candidates_path
                    parse_check_output split_xagent_rows);

# The value of the parameter of myrange that asks for the candidates (D1)
use constant TOKEN => '$cnm.candidatas';

#----------------------------------------------------------------------------
# wants_candidates($range) -> 1 if the family of this myrange asks for its candidates (D1)
#----------------------------------------------------------------------------
sub wants_candidates {
my ($range)=@_;
	return 0 if ((! defined $range) || ($range eq ''));
	return (index($range, TOKEN) >= 0) ? 1 : 0;
}

#----------------------------------------------------------------------------
# candidate_line($subtype, $params) -> "subtype<TAB>-i=Name<TAB>-f=MSSQLSERVER"
#	The parameters of the metric (cfg_monitor_agent.params, [prefix;descr;value;type]) without
#	the IP (type 2), the secrets (type 1) and the values of the credentials store ($sec.*):
#	the file only carries what the family needs to decide (D2). Tabs and line ends are removed.
#----------------------------------------------------------------------------
sub candidate_line {
my ($subtype,$params)=@_;
	my @f = ($subtype);
	$params = '' if (! defined $params);
	while ($params =~ /\[(.*?);(.*?);(.*?);(.*?)\]/g) {
		my ($prefix,$value,$type) = ($1,$3,$4);
		next if (($type eq '1') || ($type eq '2'));
		next if ($value =~ /^\$sec\./);
		$value =~ s/^"(.*)"$/$1/;
		$value =~ s/[\t\r\n]/ /g;
		push @f, "$prefix=$value";
	}
	return join("\t", @f);
}

#----------------------------------------------------------------------------
# candidates_text(\@candidates) -> the content of the file: one line per candidate
#----------------------------------------------------------------------------
sub candidates_text {
my ($cands)=@_;
	return join('', map { candidate_line($_->{'subtype'}, $_->{'params'})."\n" } @{ $cands || [] });
}

#----------------------------------------------------------------------------
# set_candidates_path($params, $path) -> the parameters of the command with the path of the file
#	in place of $cnm.candidatas (the value is not quoted by _compose_params: it has no spaces)
#----------------------------------------------------------------------------
sub set_candidates_path {
my ($params,$path)=@_;
	my $t = quotemeta(TOKEN);
	$params =~ s/$t/$path/g;
	return $params;
}

#----------------------------------------------------------------------------
# parse_check_output(\@lines) -> ($gate, \%subtypes)
#	$gate: the first line if it is a number (as today: ProvisionLite takes it as it is), undef if
#	not. \%subtypes: the next lines that are a single word, the subtypes that the family says
#	apply to the equipment (D2). Anything else (the -v of a _check) is ignored.
#----------------------------------------------------------------------------
sub parse_check_output {
my ($lines)=@_;
	my %st=();
	return (undef, \%st) if ((! $lines) || (! @$lines));
	my $gate = ($lines->[0] =~ /^\d+$/) ? $lines->[0] : undef;
	foreach my $i (1 .. $#$lines) {
		my $l = $lines->[$i];
		next if (! defined $l);
		if ($l =~ /^\s*(\w+)\s*$/) { $st{$1}=1; }
	}
	return ($gate, \%st);
}

#----------------------------------------------------------------------------
# split_xagent_rows(\@rows, \%used) -> (\%metrics2device, \%candidates, \%ranges)
#	\@rows: the agent metrics with cfg>0, hashes with subtype, myrange, descr, lapse, include,
#	cfg, script, params (what get_check_vectors reads from cfg_monitor_agent).
#	\%used: subtype => 1 for the metrics already used in the installation (D4).
#	\%metrics2device: range => [ metrics ], as today, for the families that do not ask for
#	candidates, and the cfg 2 of the ones that do. \%candidates: range => [ metrics ] for the
#	families that ask (D3), copies included (a copy has an empty myrange: it
#	is never one of the metrics of the myrange, and it is listed once per script). \%ranges: every myrange (the _check
#	that the assistant runs), with value 0.
#----------------------------------------------------------------------------
sub split_xagent_rows {
my ($rows,$used)=@_;
	my (%m2d, %cand, %ranges, %scripts, %copies) = ();
	$used = {} if (! $used);
	foreach my $r (@{ $rows || [] }) {
		my $range = defined $r->{'myrange'} ? $r->{'myrange'} : '';
		my %m = ('type'=>'xagent', 'subtype'=>$r->{'subtype'}, 'descr'=>$r->{'descr'}, 'lapse'=>$r->{'lapse'}, 'include'=>$r->{'include'});
		if ($range ne '') {
			$ranges{$range}=0;
			if (wants_candidates($range) && ($r->{'cfg'} eq '1')) {
				push @{$cand{$range}}, { %m, 'params'=>$r->{'params'} };
				$scripts{$range}{$r->{'script'}}=1 if (defined $r->{'script'});
			}
			else { push @{$m2d{$range}}, \%m; }
		}
		elsif (($r->{'cfg'} eq '1') && (defined $r->{'script'})) {
			push @{$copies{$r->{'script'}}}, { %m, 'params'=>$r->{'params'} };
		}
	}
	foreach my $range (sort keys %scripts) {
		foreach my $s (sort keys %{$scripts{$range}}) {
			foreach my $c (@{ $copies{$s} || [] }) {
				push @{$cand{$range}}, { %$c };
			}
		}
	}
	foreach my $range (keys %cand) {
		foreach my $c (@{$cand{$range}}) { $c->{'include'} = 1 if ($used->{$c->{'subtype'}}); }
	}
	return (\%m2d, \%cand, \%ranges);
}

1;
