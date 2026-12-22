package Spreadsheet::JSSS::Format::JSSS;

use Moose;
use Encode     qw(decode encode);
use File::Copy qw(copy);
use File::Find qw(find);

extends 'Spreadsheet::JSSS::Format';
with 'Spreadsheet::JSSS::Format::Role::Workbook';

sub suffix      {'.jsss'}
sub description {'JSSS workbook directory'}

sub open_directory {$_[0]->path}

sub store_directory {
    my ($self, $dir, $file) = @_;
    copy_tree($dir, $file, sub {$self->fail(@_)});
    return;
}

# Copies a directory tree byte for byte, keeping file modes. Paths are
# character strings. Anything but plain files and directories is refused.
sub copy_tree {
    my ($from, $to, $fail) = @_;
    my $root = encode('UTF-8', $from);
    my $dest = encode('UTF-8', $to);
    mkdir $dest or die "cannot create $to: $!\n";
    my @entries;
    find({no_chdir => 1, wanted => sub {push @entries, $File::Find::name}}, $root);
    for my $entry (sort @entries) {
        next if $entry eq $root;
        my $relative = substr $entry, length($root) + 1;
        my $name     = decode('UTF-8', $relative);
        if (-l $entry) {
            $fail->("symbolic link $name not copied");
        }
        elsif (-d _) {
            mkdir "$dest/$relative" or die "cannot create $to/$name: $!\n";
        }
        elsif (-f _) {
            copy($entry, "$dest/$relative") or die "cannot copy $name: $!\n";
            chmod((stat $entry)[2] & 07777, "$dest/$relative") or die "cannot copy $name: $!\n";
        }
        else {
            $fail->("$name is not a plain file");
        }
    }
    return;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::JSSS - JSSS workbook directory

=head1 SYNOPSIS

    jsss convert inventory.xlsx inventory.jsss

=head1 DESCRIPTION

The C<.jsss> format: a workbook directory as defined in
F<docs/jsss/specification.md>. As a target it is a byte-for-byte copy of the
validated workbook, including files such as F<README.md>.

=head1 METHODS

The methods of L<Spreadsheet::JSSS::Format::Role::Workbook>.

=head2 open_directory

The workbook directory itself.

=head2 store_directory

Copies the workbook directory to the target with L</copy_tree>.

=head1 FUNCTIONS

=head2 copy_tree

    Spreadsheet::JSSS::Format::JSSS::copy_tree($from, $to, $fail);

Copies the directory C<$from> to the new directory C<$to>, keeping file
modes. A symbolic link or special file calls C<$fail> with a message.
Dies on I/O errors.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format::Role::Workbook>

=cut
