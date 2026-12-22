package Spreadsheet::JSSS::CLI;

use strict;
use warnings;
use Encode       qw(decode encode);
use Getopt::Long ();
use Pod::Usage   qw(pod2usage);
use Spreadsheet::JSSS;

my %COMMANDS = (
    validate => {options => ['strict'],          args => [1, 2]},
    recalc   => {options => ['strict'],          args => [1, 2]},
    convert  => {options => ['force', 'strict'], args => [2, 2]},
    docdir   => {options => [],                  args => [0, 0]},
);

sub run {
    my ($class, %args) = @_;
    my $pod  = $args{pod_file} // $0;
    my @argv;
    for my $bytes (@{$args{argv} // []}) {
        my $text = eval {decode('UTF-8', $bytes, Encode::FB_CROAK | Encode::LEAVE_SRC)};
        return _usage($pod, 'argument is not valid UTF-8') unless defined $text;
        push @argv, $text;
    }

    my %global;
    my $parser = Getopt::Long::Parser->new(config => [qw(no_ignore_case require_order)]);
    {
        local $SIG{__WARN__} = sub {print STDERR encode('UTF-8', "jsss: $_[0]")};
        return _usage($pod) unless $parser->getoptionsfromarray(\@argv, \%global, 'help|h', 'version');
    }
    return _help($pod) if $global{help};
    if ($global{version}) {
        print "jsss $Spreadsheet::JSSS::VERSION\n";
        return 0;
    }

    my $command = shift @argv;
    return _usage($pod, 'missing command') unless defined $command;
    if ($command eq 'help') {
        return _help($pod) unless @argv;
        return _usage($pod, 'help takes at most one command') if @argv > 1;
        return _usage($pod, "unknown command '$argv[0]'") unless $COMMANDS{$argv[0]} || $argv[0] eq 'help';
        return _help($pod, $argv[0]);
    }
    my $spec = $COMMANDS{$command} or return _usage($pod, "unknown command '$command'");

    my %options;
    my $command_parser = Getopt::Long::Parser->new(config => [qw(no_ignore_case)]);
    {
        local $SIG{__WARN__} = sub {print STDERR encode('UTF-8', "jsss $command: $_[0]")};
        return _usage($pod, undef, $command)
            unless $command_parser->getoptionsfromarray(\@argv, \%options, 'help|h', @{$spec->{options}});
    }
    return _help($pod, $command) if $options{help};
    my ($min, $max) = @{$spec->{args}};
    return _usage($pod, 'wrong number of arguments', $command) if @argv < $min || @argv > $max;

    return _validate(\%options, @argv) if $command eq 'validate';
    return _recalc(\%options, @argv)   if $command eq 'recalc';
    return _docdir()                   if $command eq 'docdir';
    return _convert($pod, \%options, @argv);
}

sub _convert {
    my ($pod, $options, $source, $target) = @_;
    # Exiting, unlike a killed process, deletes the scratch directory. An ignored
    # signal stays ignored, as under nohup.
    my %status = (HUP => 129, INT => 130, TERM => 143);
    my @signals = grep {($SIG{$_} // '') ne 'IGNORE'} keys %status;
    local @SIG{@signals} = map {my $status = $status{$_}; sub {exit $status}} @signals;
    my $diagnostics = eval {
        Spreadsheet::JSSS->convert($source, $target, force => $options->{force}, strict => $options->{strict});
    };
    unless ($diagnostics) {
        my $error = $@;
        return _usage($pod, $1, 'convert') if $error =~ /\AUsage: (.*?)(?: at \S+ line \d+\.)?\n?\z/s;
        print STDERR encode('UTF-8', "jsss convert: $error");
        return 3;
    }
    return _print_diagnostics($diagnostics);
}

sub _docdir {
    print Spreadsheet::JSSS->docdir, "\n";
    return 0;
}

sub _recalc {
    my ($options, $workbook, $worksheet) = @_;
    my $result = eval {
        Spreadsheet::JSSS->recalc($workbook, worksheet => $worksheet, strict => $options->{strict});
    };
    unless ($result) {
        print STDERR encode('UTF-8', "jsss recalc: $@");
        return 3;
    }
    my $status = _print_diagnostics($result->{diagnostics});
    for my $file (sort keys %{$result->{updated}}) {
        my $count = @{$result->{updated}{$file}};
        print STDERR encode('UTF-8', "$file: $count " . ($count == 1 ? 'row' : 'rows') . " updated\n");
    }
    return $status;
}

sub _print_diagnostics {
    my ($diagnostics) = @_;
    print encode('UTF-8', $_->as_string . "\n") for @$diagnostics;
    return (grep {$_->is_error} @$diagnostics) ? 1 : 0;
}

sub _validate {
    my ($options, $workbook, $worksheet) = @_;
    my $diagnostics = eval {
        Spreadsheet::JSSS->validate($workbook, worksheet => $worksheet, strict => $options->{strict});
    };
    unless ($diagnostics) {
        print STDERR encode('UTF-8', "jsss validate: $@");
        return 3;
    }
    return _print_diagnostics($diagnostics);
}

sub _help {
    my ($pod, $command) = @_;
    pod2usage(
        -input    => $pod,
        -output   => \*STDOUT,
        -exitval  => 'NOEXIT',
        -verbose  => 99,
        -sections => defined $command ? ["COMMANDS/$command", 'EXIT STATUS'] : 'NAME|SYNOPSIS|COMMANDS|EXIT STATUS',
    );
    return 0;
}

sub _usage {
    my ($pod, $message, $command) = @_;
    pod2usage(
        -input   => $pod,
        -output  => \*STDERR,
        -exitval => 'NOEXIT',
        (defined $message ? (-message => encode('UTF-8', 'jsss' . (defined $command ? " $command" : '') . ": $message")) : ()),
        (defined $command
            ? (-verbose => 99, -sections => "COMMANDS/$command")
            : (-verbose => 0)),
    );
    return 2;
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::CLI - command line interface behind the jsss tool

=head1 SYNOPSIS

    use Spreadsheet::JSSS::CLI;
    exit Spreadsheet::JSSS::CLI->run(argv => \@ARGV);

=head1 DESCRIPTION

Parses the arguments of the F<jsss> command, dispatches the command, and
returns the exit status. Help and usage text come from the POD of the script,
so the manual page and the command output cannot differ. Commands, options and
exit statuses are documented in the F<jsss> manual page.

=head1 METHODS

=head2 run

    my $status = Spreadsheet::JSSS::CLI->run(argv => \@args, pod_file => $path);

Runs one command line and returns the exit status (C<0>, C<1>, C<2> or C<3>).
It does not call C<exit>. C<argv> is an array reference of arguments without
the program name. C<pod_file> names the file whose POD supplies help and usage
text; it defaults to C<$0>, the F<jsss> script.

=head1 SEE ALSO

L<Spreadsheet::JSSS>, the F<jsss> manual page.

=cut
