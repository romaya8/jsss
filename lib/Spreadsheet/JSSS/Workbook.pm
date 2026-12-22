package Spreadsheet::JSSS::Workbook;

use Moose;
use Carp       qw(croak);
use Encode     qw(decode encode);
use File::Temp ();
use Path::Tiny ();

has path       => (is => 'ro', isa => 'Str', required => 1);
has index      => (is => 'ro', isa => 'HashRef', default => sub { {} });
has worksheets => (is => 'ro', isa => 'ArrayRef', default => sub { [] });

sub worksheet {
    my ($self, $name) = @_;
    my ($sheet) = grep {$_->name eq $name} @{$self->worksheets};
    return $sheet;
}

sub save {
    my ($self) = @_;
    my @pending = grep {$_->changed_lines} @{$self->worksheets};
    my @written;
    my $ok = eval {
        for my $sheet (@pending) {
            my $target = Path::Tiny::path(encode('UTF-8', $sheet->path));
            my @stat   = stat $target or die 'cannot read ' . $sheet->path . ": $!\n";
            # A fresh name, created with O_EXCL, never follows a planted link.
            my $temp = File::Temp->new(
                DIR      => $target->parent->stringify,
                TEMPLATE => '.' . $target->basename . '.XXXXXXXX',
                SUFFIX   => '.tmp',
                UNLINK   => 0,
            );
            push @written, [$temp->filename, $target];
            _write_file($temp, $sheet->content, $stat[2] & 07777, $sheet->path);
        }
        1;
    };
    unless ($ok) {
        my $error = $@;
        unlink map {$_->[0]} @written;
        croak $error;
    }
    my @replaced;
    while (my $pair = shift @written) {
        my ($temp, $target) = @$pair;
        unless (rename $temp, $target) {
            my $error = 'cannot replace ' . decode('UTF-8', "$target") . ": $!";
            unlink $temp, map {$_->[0]} @written;
            $error .= '; already replaced: ' . join ', ', @replaced if @replaced;
            croak $error;
        }
        push @replaced, $pending[@replaced]->file;
    }
    return [map {$_->file} @pending];
}

# Writes and syncs the temporary file, so that the rename never exposes a
# partially written worksheet.
sub _write_file {
    my ($fh, $content, $mode, $name) = @_;
    binmode $fh;
    print {$fh} $content or die "cannot write $name: $!\n";
    $fh->flush && $fh->sync or die "cannot write $name: $!\n";
    chmod $mode, $fh->filename or die "cannot write $name: $!\n";
    close $fh or die "cannot write $name: $!\n";
    return;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Workbook - an opened JSSS workbook directory

=head1 SYNOPSIS

    my $workbook = Spreadsheet::JSSS->open('inventory.jsss');
    my $sheet    = $workbook->worksheet('Products');
    $sheet->set_row(2, [ 'A-100', 12, 1200 ]);
    $workbook->save;

=head1 DESCRIPTION

Holds the decoded F<index.json> and the worksheets of one workbook. Edits are
made on the worksheets and written back with L</save>.

=head1 ATTRIBUTES

=over 4

=item path

Path of the workbook directory.

=item index

The decoded F<index.json> as a hash reference, with numbers as
L<Spreadsheet::JSSS::JSON/Spreadsheet::JSSS::JSON::Number> objects.

=item worksheets

Array reference of L<Spreadsheet::JSSS::Worksheet> objects in index order.

=back

=head1 METHODS

=head2 worksheet

    my $sheet = $workbook->worksheet($name);

Returns the worksheet with this name from the index, or C<undef> if there is
none.

=head2 save

    $workbook->save;

Writes every worksheet with changed lines and returns an array reference of
their file names. Unchanged worksheets are not touched.

Each changed worksheet is first written completely to a new temporary file
in the workbook directory, with the mode of the original, and synced to disk.
The file is named C<.FILE.XXXXXXXX.tmp> with a random part and created
exclusively, so a leftover never looks like a worksheet and an existing file
or link of that name is never written through. Only after all temporary files
are written are they renamed over the originals, so a reader never sees a
partial file. The directory is not synced after the renames.

If writing fails, the temporary files are removed, no worksheet is replaced,
and C<save> croaks. It also croaks if a changed worksheet file no longer
exists. If a rename fails, the remaining temporary files are removed and the
message names the worksheets already replaced; each file is still complete.

=head1 SEE ALSO

L<Spreadsheet::JSSS>, L<Spreadsheet::JSSS::Worksheet>

=cut
