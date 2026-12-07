#####################################################################################################
# File: (CNMControl::Text.pm)
# Description:
#	Text in and out of cnm-control, in UTF-8 (0053, 7-dic-2026). Inside the program every text
#	is a string of characters: the files of the user (CNMControl::Profile::read_file) and the
#	database (Crawler::Store, mysql_enable_utf8) give characters. They are written in UTF-8:
#	- utf8_io(): the screen (STDOUT, STDERR); again after each time they are redirected.
#	  raw_io(): as before, without encoding, for the output of the engine (engine.log).
#	- json_text($data,$pretty): JSON as characters, to print or to write in a file opened with
#	  '>:encoding(UTF-8)'. json_bytes($data,$pretty): JSON in UTF-8 bytes, for sysopen and for
#	  the fingerprints (sha256_hex wants bytes: with a character over 255 it dies).
#	- decode_bytes($bytes): what cnm-control wrote, back to characters. UTF-8; and if it is not
#	  (files written before 0053: a 'ñ' was the byte F1), as Latin-1, which is how they were
#	  written.
#	Before 0053 a 'ñ' went out as the byte F1: on the screen, a sign that is not the letter; in a file of export, a file
#	that read_file rejects as not UTF-8 (measured in cnm-11-8-test, 7-dic-2026).
# Set Tab=3
#####################################################################################################
package CNMControl::Text;
$VERSION='0.2';
use strict;
use JSON;
use Exporter 'import';
our @EXPORT_OK = qw(utf8_io raw_io json_text json_bytes decode_bytes deep_copy);

# binmode without layer first: so that the encoding layer is never pushed twice
sub utf8_io { foreach my $h (@_ ? @_ : (\*STDOUT, \*STDERR)) { binmode($h); binmode($h, ':encoding(UTF-8)'); } return 1; }
sub raw_io  { foreach my $h (@_ ? @_ : (\*STDOUT, \*STDERR)) { binmode($h); } return 1; }

sub json_text  { my ($d,$pretty)=@_; my $j = JSON->new->canonical(1); $j->pretty if ($pretty); return $j->encode($d); }
sub json_bytes { my ($d,$pretty)=@_; my $j = JSON->new->utf8->canonical(1); $j->pretty if ($pretty); return $j->encode($d); }

# deep_copy($data): a copy that shares nothing, through JSON: what is done to the original
# (validate it, compare a number with a text) does not reach it
sub deep_copy { my $d=shift; return JSON->new->utf8->decode(json_bytes($d)); }

sub decode_bytes {
my $t=shift;
	return $t if ((! defined $t) || utf8::is_utf8($t));
	my $c = $t;
	return $c if (utf8::decode($c));
	return $t;		# Latin-1: each byte, its character
}

1;
