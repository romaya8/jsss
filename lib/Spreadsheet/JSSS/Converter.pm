package Spreadsheet::JSSS::Converter;

use Moose;
use Carp           qw(croak);
use Encode         qw(decode encode);
use File::Basename qw(basename dirname);
use File::Temp     ();
use POSIX          ();
use Scalar::Util   qw(blessed);
use Spreadsheet::JSSS;
use Spreadsheet::JSSS::Diagnostic;
use Spreadsheet::JSSS::Format;

has force  => (is => 'ro', isa => 'Bool', default => 0);
has strict => (is => 'ro', isa => 'Bool', default => 0);
# Overrides of the resource limits of Spreadsheet::JSSS::Format, for tests.
has limits => (is => 'ro', isa => 'HashRef', default => sub { {} });

sub format_of {
    my ($class, $path) = @_;
    my $format = Spreadsheet::JSSS::Format->class_for($path) or return undef;
    return substr $format->suffix, 1;
}

sub convert {
    my ($self, $source, $target) = @_;
    # Shell completion adds a slash to a workbook directory.
    s{(?<=[^/])/+\z}{} for $source, $target;
    my ($from, $to) = $self->_check_usage($source, $target);

    my $work = File::Temp->newdir(
        DIR      => encode('UTF-8', dirname($target)),
        TEMPLATE => encode('UTF-8', '.' . basename($target)) . '.XXXXXXXX',
    );
    my $scratch = decode('UTF-8', $work->dirname);
    my $payload = "$scratch/" . basename($target);
    my $losses;
    my $ok = eval {
        $losses = $self->_convert($from->new(path => $source, %{$self->limits}),
            $to->new(path => $target, %{$self->limits}), $scratch, $payload);
        1;
    };
    unless ($ok) {
        my $error = $@;
        return [$error] if blessed $error && $error->isa('Spreadsheet::JSSS::Diagnostic');
        croak $error;
    }
    return $losses if grep {$_->is_error} @$losses;
    if ($self->strict && @$losses) {
        return [map {Spreadsheet::JSSS::Diagnostic->new(%$_, severity => 'error')} @$losses];
    }
    $self->_install($payload, $target, $work);
    return $losses;
}

sub _check_usage {
    my ($self, $source, $target) = @_;
    my $from = Spreadsheet::JSSS::Format->class_for($source) or croak "Usage: unknown format of $source";
    my $to   = Spreadsheet::JSSS::Format->class_for($target) or croak "Usage: unknown format of $target";
    croak 'Usage: cannot read ' . $from->description unless $from->can_read;
    croak 'Usage: cannot write ' . $to->description  unless $to->can_write;
    croak 'Usage: SOURCE or TARGET must be a JSSS workbook or archive' unless $from->is_workbook || $to->is_workbook;
    my $bytes = encode('UTF-8', $target);
    if (-e $bytes || -l $bytes) {
        croak "Usage: $target exists; use --force to replace it" unless $self->force;
        croak "Usage: $target is a directory but not a JSSS workbook"
            if -d $bytes && !-l $bytes && !-f "$bytes/index.json";
        my @source = stat encode('UTF-8', $source);
        my @target = stat $bytes;
        croak 'Usage: SOURCE and TARGET are the same' if @source && @target && "@source[0,1]" eq "@target[0,1]";
    }
    return ($from, $to);
}

sub _convert {
    my ($self, $source, $target, $scratch, $payload) = @_;
    my @losses;
    if ($source->is_workbook) {
        my $dir    = $source->open_directory("$scratch/source");
        my @errors = grep {$_->is_error} @{Spreadsheet::JSSS->validate($dir)};
        return \@errors if @errors;
        if ($target->is_workbook) {
            $target->store_directory($dir, $payload);
        }
        else {
            require Spreadsheet::JSSS::Convert::Export;
            my $export = Spreadsheet::JSSS::Convert::Export->new(workbook => Spreadsheet::JSSS->open($dir),
                file => $source->path, max_formula => $target->max_export_formula);
            my $sheets = $export->sheets;
            push @losses, @{$export->losses}, @{$target->write_sheets($sheets, $payload) // []};
        }
    }
    else {
        require Spreadsheet::JSSS::Convert::Import;
        my $sheets = $source->read_sheets;
        $source->check_names($sheets);
        $source->check_grid($sheets);
        my $dir    = "$scratch/import.jsss";
        my $import = Spreadsheet::JSSS::Convert::Import->new(sheets => $sheets, file => $source->path);
        $import->write($dir);
        push @losses, map {@{$_->losses}} @$sheets;
        push @losses, @{$import->losses};
        my @errors = grep {$_->is_error} @{Spreadsheet::JSSS->validate($dir)};
        $source->fail('imported workbook is invalid: ' . $errors[0]->message) if @errors;
        $target->store_directory($dir, $payload);
    }
    return \@losses;
}

# Renames the finished target into place. An existing target is first moved
# into the scratch directory and only deleted with it, after the new target
# is in place; if that rename fails, the old target is put back, and if that
# fails too, the scratch directory is kept. Signals wait meanwhile: a handler
# that exits or dies would delete the old target with the scratch directory.
sub _install {
    my ($self, $payload, $target, $work) = @_;
    my $scratch = decode('UTF-8', $work->dirname);
    my $new = encode('UTF-8', $payload);
    my $to  = encode('UTF-8', $target);
    unless (-e $to || -l $to) {
        rename $new, $to or croak "cannot create $target: $!";
        return;
    }
    my $old = encode('UTF-8', "$scratch/.replaced");
    my $before = POSIX::SigSet->new;
    POSIX::sigprocmask(POSIX::SIG_BLOCK(), POSIX::SigSet->new(map {POSIX->can("SIG$_")->()} qw(HUP INT TERM ALRM)), $before);
    my $error;
    if (!rename $to, $old) {
        $error = "cannot replace $target: $!";
    }
    elsif (!rename $new, $to) {
        $error = "cannot replace $target: $!";
        unless (rename $old, $to) {
            $work->unlink_on_destroy(0);
            $error .= '; the old target is left at ' . decode('UTF-8', $old) . ": $!";
        }
    }
    POSIX::sigprocmask(POSIX::SIG_SETMASK(), $before);
    croak $error if defined $error;
    return;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Converter - convert between JSSS workbooks and spreadsheet files

=head1 SYNOPSIS

    my $converter   = Spreadsheet::JSSS::Converter->new(force => 1);
    my $diagnostics = $converter->convert('inventory.xlsx', 'inventory.jsss');
    print $_->as_string, "\n" for @$diagnostics;

=head1 DESCRIPTION

Converts in either direction, with a JSSS workbook or archive on one side.
The target is written completely or not at all. Whatever the target cannot
represent is returned as a warning diagnostic per affected item, never
dropped silently. The mapping rules and resource limits are in
F<docs/jsss/conversion.md>.

The formats are the classes below L<Spreadsheet::JSSS::Format>, chosen by
the end of the file name:

    *.jsss       JSSS workbook      source, target
    *.jsss.zip   JSSS archive       source, target
    *.xlsx       Office Open XML    source, target
    *.xls        Excel 97-2003      source, target
    *.ods        OpenDocument       source only

The target is first written into a new directory next to it, named
C<.TARGET.XXXXXXXX>, and renamed into place when complete. With C<force>, an
existing target is moved into that directory first and deleted with it after
the new target is in place; if the new target cannot be renamed into place,
the old one is moved back.

=head1 METHODS

=head2 new

    Spreadsheet::JSSS::Converter->new(force => $bool, strict => $bool);

With C<force>, an existing target is replaced; an existing directory only if
it is a JSSS workbook. With C<strict>, any loss is an error: it is reported
with severity C<error> and nothing is written.

=head2 convert

    my $diagnostics = $converter->convert($source, $target);

Returns an array reference of L<Spreadsheet::JSSS::Diagnostic> objects.
After a conversion they are the losses, warnings with C<worksheet> and
C<cell> set. If anything is an error, nothing was written: a JSSS source
with validation errors, a source that cannot be read or exceeds the
resource limits, or any loss with C<strict>.

Croaks with a message starting C<Usage: > for an unknown or unsupported
format or combination, or an existing target without C<force>, and with
another message for I/O errors.

=head2 format_of

    my $format = Spreadsheet::JSSS::Converter->format_of($path);

Class method. Returns the suffix of the format matching the name without
its leading dot, such as C<jsss>, C<jsss.zip> or C<xlsx>, or C<undef> for any
other name.

=head1 SEE ALSO

L<Spreadsheet::JSSS>, L<Spreadsheet::JSSS::Format>, F<docs/jsss/conversion.md>

=cut
