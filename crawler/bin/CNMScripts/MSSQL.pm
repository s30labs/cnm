#-------------------------------------------------------------------------------------------
# Fichero: CNMScripts/MSSQL.pm
# Descripcion:
#-------------------------------------------------------------------------------------------
use CNMScripts;
package CNMScripts::MSSQL;
@ISA=qw(CNMScripts);

use strict;
use Digest::MD5 qw(md5_hex);
use Text::Diff;
use JSON;
use Time::Local;
use IO::CaptureOutput qw/capture/;
use Data::Dumper;
use Encode qw(encode_utf8);

my $VERSION = '1.00';

#-------------------------------------------------------------------------------------------
# Funcion: Constructor
# Descripcion: Crea un objeto del tipo CNMScripts::MSSQL
#-------------------------------------------------------------------------------------------
sub new {
my ($class,%arg) =@_;


   my $self=$class->SUPER::new(%arg);
   $self->{_cmd} = $arg{cmd} || "docker run --rm --stop-timeout __TIMEOUT__ __CONTAINER_NAME__ microsoft/mssql-tools:stable /opt/mssql-tools/bin/sqlcmd -C -y 0 -l 2 -S ";
   $self->{_host} = $arg{host} || '';
   $self->{_port} = $arg{port} || '1433';
   $self->{_user} = $arg{user} || '';
   $self->{_pwd} = $arg{pwd} || '';
   $self->{_db} = $arg{db} || '';
   $self->{_sqlcmd} = $arg{sqlcmd} || 'SELECT @@VERSION';
   $self->{_host_status} = $arg{host_status} || {};
   $self->{_container} = $arg{container} || '';

   return $self;
}

#----------------------------------------------------------------------------
# cmd
#----------------------------------------------------------------------------
sub cmd {
my ($self,$cmd) = @_;
   if (defined $cmd) {
      $self->{_cmd}=$cmd;
   }
   else { 
		my $timeout = $self->{_timeout} || 1;
		$self->{_cmd} =~ s/__TIMEOUT__/$timeout/;
		return $self->{_cmd}; 
	}
}

#----------------------------------------------------------------------------
# host
#----------------------------------------------------------------------------
sub host {
my ($self,$host) = @_;
   if (defined $host) {
      $self->{_host}=$host;
   }
   else { return $self->{_host}; }
}

#----------------------------------------------------------------------------
# port
#----------------------------------------------------------------------------
sub port {
my ($self,$port) = @_;
   if (defined $port) {
      $self->{_port}=$port;
   }
   else { return $self->{_port}; }
}

#----------------------------------------------------------------------------
# user
#----------------------------------------------------------------------------
sub user {
my ($self,$user) = @_;
   if (defined $user) {
      $self->{_user}=$user;
   }
   else { return $self->{_user}; }
}

#----------------------------------------------------------------------------
# pwd
#----------------------------------------------------------------------------
sub pwd {
my ($self,$pwd) = @_;
   if (defined $pwd) {
      $self->{_pwd}=$pwd;
   }
   else { return $self->{_pwd}; }
}

#----------------------------------------------------------------------------
# cmd_for_log($cmd)
# The command with the password covered (-P ***), to write it in the log
# (REG-CNM-Seguridad 4.180). Only the text of the log changes: the command that
# runs is the same, with the password where it was.
#----------------------------------------------------------------------------
sub cmd_for_log {
my ($self,$cmd) = @_;

   my $pwd = $self->pwd();
   return $cmd if ((! defined $pwd) || ($pwd eq ''));
   my ($tok,$hidden) = (' -P '.$pwd.' ', ' -P *** ');
   my $i = index($cmd,$tok);
   while ($i >= 0) {
      substr($cmd,$i,length($tok)) = $hidden;
      $i = index($cmd,$tok,$i+length($hidden));
   }
   return $cmd;
}

#----------------------------------------------------------------------------
# db
#----------------------------------------------------------------------------
sub db {
my ($self,$db) = @_;
   if (defined $db) {
      $self->{_db}=$db;
   }
   else { return $self->{_db}; }
}

#----------------------------------------------------------------------------
# sqlcmd
#----------------------------------------------------------------------------
sub sqlcmd {
my ($self,$sqlcmd) = @_;
   if (defined $sqlcmd) {
      $self->{_sqlcmd}=$sqlcmd;
   }
   else { return $self->{_sqlcmd}; }
}

#----------------------------------------------------------------------------
# host_status
#----------------------------------------------------------------------------
sub host_status {
my ($self,$host,$status) = @_;
   if (defined $host) {
		if (defined $status) {
      	$self->{_host_status}->{$host}=$status;
		}
		else { 
			if (exists $self->{_host_status}->{$host}) {
				return $self->{_host_status}->{$host}; 
			}
			else { return 0; }
		}
   }
   else { return $self->{_host_status}; }
}


#----------------------------------------------------------------------------
# container
#----------------------------------------------------------------------------
sub container {
my ($self,$container) = @_;
   if (defined $container) {
      $self->{_container}=$container;
   }
   else { return $self->{_container}; }
}

#----------------------------------------------------------------------------
# check_remote_port
#----------------------------------------------------------------------------
sub check_remote_port {
my ($self,$ip)=@_;

	my $TIMEOUT=3;
	my $REMOTE_PORT = $self->port() || '1433';
	my ($rc,$lapse) = $self->check_tcp_port($ip,$REMOTE_PORT,$TIMEOUT);
	if (! $rc) {
      $self->err_str('MSSQL_REMOTE_TIMEOUT');
      $self->err_num(1);
	}
	return ($rc,$lapse);
}


#----------------------------------------------------------------------------
# check_remote
#----------------------------------------------------------------------------
sub check_remote {
my ($self,$ip)=@_;


   $self->err_str('[OK]');
   $self->err_num(0);
	my ($rc,$stdout,$stderr)=(1,'','');

	my $database_option = '';
	if ($self->db() ne '') { $database_option = ' -d '.$self->db();}

	#my $CMD="docker run microsoft/mssql-tools /opt/mssql-tools/bin/sqlcmd -y 0 -l 2 -S $ip -d $db -U $user -P $pwd -Q \"$sqlcmd\"";
	my $CMD=$self->cmd().' '.$self->host().','.$self->port().' -U '.$self->user().' -P '.$self->pwd.''.$database_option.' -Q "SELECT @@VERSION"';
	my $container_name=$self->container();
	if ($container_name eq '') { $CMD =~ s/__CONTAINER_NAME__//; }
	else { $CMD =~ s/__CONTAINER_NAME__/--name $container_name/; }

	$self->wait_for_docker();
	$self->log('info',"DOCKERRUN >> microsoft/mssql-tools");
	capture sub { $rc=system($CMD); } => \$stdout, \$stderr;

   if ($stderr ne '') {
      $stderr=~s/\n/\. /g;
      $self->log('info',"check_remote >> **ERROR** [$rc] >> $stderr");
      $self->err_str("[ERR] $stderr");
      $self->err_num(1);
      $rc=0;
   }

   # Without a password sqlcmd may end writing nothing: an empty answer is not a valid
   # credential. OK only if SELECT @@VERSION answers (measured in wwcnmprd03, 23-dic-2026:
   # without the password, 7 of 7 credentials gave OK, one of them of a server that does not answer)
   elsif ($stdout !~ /Microsoft SQL Server/) {
      $self->log('info',"check_remote >> **ERROR** [$rc] >> sin respuesta de SQL Server");
      $self->err_str("[ERR] sin respuesta de SQL Server");
      $self->err_num(1);
      $rc=0;
   }

   else {
		$stdout=~s/\n/ /g;
      $self->log('info',"check_remote >> OK $stdout");
   }

   return $rc;

}

#----------------------------------------------------------------------------
# sqlcmd_rum
#----------------------------------------------------------------------------
sub sqlcmd_run {
my ($self,$sql,$params)=@_;

   #$|=1;
   my $host = $self->host();
   my $port = $self->port();
   my $status = $self->host_status($host);

   if ($status > 0) {
      $self->log('info',"sqlcmd_run >>SALTO HOST $host status=$status sql=$sql");
      return;
   }

	my $separator_option = '';
	my $sqlcmd = 'SET NOCOUNT ON;'.$sql;
	if ((defined $params) && (ref($params) eq 'HASH')) {
		if ( (exists $params->{'json'}) && ($params->{'json'} eq '1') ) { $sqlcmd .= ' FOR JSON AUTO'; }
		else { 
			$separator_option = " -s '|' "; 
			if (exists $params->{'separator'}) { $separator_option = " -s '".$params->{'separator'}."' "; }
		}
	}

   my ($rc,$stdout,$stderr)=(0,'','');
   $self->err_str('[OK]');
   $self->err_num(0);

	my $fields = [];
	if ((exists $params->{'fields'}) && (ref($params->{'fields'}) eq 'ARRAY')) { $fields = $params->{'fields'}; }

   my $database_option = '';
   if ($self->db() ne '') { $database_option = ' -d '.$self->db();}

   my $cmdc = $self->cmd().' '.$host.','.$port.' -U '.$self->user().' -P '.$self->pwd.' '.$database_option.' '.$separator_option.' -Q "'.$sqlcmd.'"';

   my $container_name=$self->container();
   if ($container_name eq '') { $cmdc =~ s/__CONTAINER_NAME__//; }
   else { $cmdc =~ s/__CONTAINER_NAME__/--name $container_name/; }

	$self->wait_for_docker();
	$self->log('info',"DOCKERRUN [$container_name] >> microsoft/mssql-tools");
   $self->log('info',"sqlcmd_run [$container_name] >> ".$self->cmd_for_log($cmdc));

	capture sub { $rc=system($cmdc); } => \$stdout, \$stderr;

	my $data=[];
   if ($stderr ne '') {

      # Para evitar salidas espureas
      $stderr=~s/\n/ /g;
      $self->err_str($stderr);
      $self->err_num(10);
      $self->log('error',"sqlcmd_run >> **ERROR** stderr=$stderr (cmdc=".$self->cmd_for_log($cmdc).")");
   }

	elsif ($params->{'json'} eq '1') {

      $stdout=~s/\r//g;
  	   $stdout=~s/\n//g;

		#my $json = JSON->new();
		#my $stdout_utf8 = encode_utf8($stdout);
		#$stdout_utf8=~s/\x{0}//g;
		#eval {
		#	$data = $json->decode($stdout_utf8);
		#};

   	my $json = JSON->new->utf8;                    # la entrada son bytes UTF-8
   	(my $stdout_clean = $stdout) =~ s/\x{0}//g;
   	eval { $data = $json->decode($stdout_clean); };



		if ($@) {
			$data=[];
			my $err_full="$stdout - $@";
			$self->err_str($err_full);
	      $self->err_num(11);
		   $self->log('error',"sqlcmd_run >> **ERROR JSON** $err_full (cmdc=".$self->cmd_for_log($cmdc).")");
		}
	}
	else {
		my @lines = split (/\n/, $stdout);
		my @result=();
		foreach my $l (@lines) {
			$l=~s/\r//g;		
			$self->log('debug',"sqlcmd_run >> NO JSON LINE >> $l");
			my %x = ();
			my @c = split(/\|/,$l);
			my $i=0;
			foreach my $f (@$fields) { 
				$x{'label'} = $f;
				$x{'value'} = $c[$i];
				#$x{$f}=$c[$i]; 
				$i++;
			}
			push @$data,\%x;		
		}		
	}

   $self->host_status($host,$self->err_num());

   return $data;

}

1;
__END__

