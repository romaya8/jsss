package Spreadsheet::JSSS::Format::JSSSZip;

use Moose;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);
use Encode       qw(decode encode);
use File::Basename qw(basename);
use File::Find   qw(find);
use Spreadsheet::JSSS::Format::JSSS;

extends 'Spreadsheet::JSSS::Format';
with 'Spreadsheet::JSSS::Format::Role::Workbook', 'Spreadsheet::JSSS::Format::Role::Package';

sub suffix      {'.jsss.zip'}
sub description {'JSSS workbook archive'}

# The workbook directory an archive contains: its own name without .zip.
sub _top {basename($_[0]->path) =~ s/\.zip\z//ir}

sub _check_depth {
    my ($self, $names) = @_;
    $self->fail('path of more than ' . $self->max_depth . ' names') if $names > $self->max_depth;
    return;
}

sub open_directory {
    my ($self, $scratch) = @_;
    my $top = $self->_top;
    my @entries;
    my %seen;
    # Every entry is checked before anything is extracted.
    for my $member ($self->zip_members) {
        my $bytes = $member->fileName;
        my $name  = eval {decode('UTF-8', $bytes, Encode::FB_CROAK | Encode::LEAVE_SRC)}
            // $self->fail('entry name is not UTF-8');
        $self->fail("unsafe path $name") if $name =~ m{\A/|\\|\A[A-Za-z]:|[\x00-\x1F\x7F]};
        $self->fail("symbolic link $name") if $member->isSymbolicLink;
        my $is_dir = $member->isDirectory;
        my @parts  = split m{/}, $name =~ s{/\z}{}r, -1;
        $self->_check_depth(scalar @parts);
        $self->fail("unsafe path $name") if grep {$_ eq '' || $_ eq '.' || $_ eq '..'} @parts;
        $self->fail("entry $name outside $top/") unless $parts[0] eq $top;
        my $key = join '/', @parts;
        $self->fail("duplicate entry $name") if $seen{$key}++;
        push @entries, [$member, \@parts, $is_dir];
    }
    $self->fail('empty archive') unless @entries;

    my $root = encode('UTF-8', $scratch);
    mkdir $root or die "cannot create $scratch: $!\n";
    for my $entry (@entries) {
        my ($member, $parts, $is_dir) = @$entry;
        my $path = $root;
        for my $i (0 .. $#$parts) {
            $path .= '/' . encode('UTF-8', $parts->[$i]);
            last if $i == $#$parts && !$is_dir;
            next if -d $path;
            $self->fail('entry ' . join('/', @$parts) . ' is both a file and a directory') if -e $path;
            mkdir $path or die "cannot create $path: $!\n";
        }
        next if $is_dir;
        $self->fail('entry ' . join('/', @$parts) . ' is both a file and a directory') if -e $path;
        my $content = $self->inflate($member);
        open my $fh, '>:raw', $path or die "cannot write $path: $!\n";
        print {$fh} $content or die "cannot write $path: $!\n";
        close $fh or die "cannot write $path: $!\n";
    }
    return "$scratch/$top";
}

sub store_directory {
    my ($self, $dir, $file) = @_;
    my $top  = encode('UTF-8', $self->_top);
    my $root = encode('UTF-8', $dir);
    my @entries;
    find({no_chdir => 1, wanted => sub {push @entries, $File::Find::name}}, $root);
    my $zip = Archive::Zip->new;
    for my $entry (sort @entries) {
        my $relative = $entry eq $root ? '' : substr $entry, length($root) + 1;
        my $name     = length $relative ? "$top/$relative" : $top;
        $self->_check_depth(1 + $name =~ tr{/}{});
        if (-l $entry) {
            $self->fail('symbolic link ' . decode('UTF-8', $relative) . ' not packed');
        }
        elsif (-d _) {
            my $member = $zip->addDirectory("$name/");
            $member->unixFileAttributes(0755);
        }
        elsif (-f _) {
            my $member = $zip->addFile($entry, $name) or die "cannot read $entry\n";
            $member->desiredCompressionMethod(COMPRESSION_DEFLATED);
            $member->unixFileAttributes(0644);
        }
        else {
            $self->fail(decode('UTF-8', $relative) . ' is not a plain file');
        }
    }
    local $Archive::Zip::ErrorHandler = sub { };
    $zip->writeToFileNamed(encode('UTF-8', $file)) == AZ_OK or die "cannot write $file\n";
    return;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::JSSSZip - JSSS workbook archive

=head1 SYNOPSIS

    jsss convert inventory.jsss inventory.jsss.zip
    jsss convert inventory.jsss.zip inventory.jsss

=head1 DESCRIPTION

The C<.jsss.zip> format: a ZIP archive holding one workbook directory named
like the archive without C<.zip>, as defined under "Archives" in
F<docs/jsss/specification.md>.

Unpacking checks every entry before extracting any: names must be UTF-8 and
relative, without backslashes, drive letters, control characters, empty,
C<.> or C<..> components, of at most C<max_depth> names, and inside the
workbook directory; symbolic links and duplicate names are refused. Packing
refuses a deeper path as well. Files are unpacked and packed byte for
byte; packing stores files with mode 0644 and directories with 0755.

=head1 METHODS

The methods of L<Spreadsheet::JSSS::Format::Role::Workbook>.

=head2 open_directory

Checks and unpacks the archive into the scratch directory.

=head2 store_directory

Packs the workbook directory into the target archive.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format::Role::Workbook>,
L<Spreadsheet::JSSS::Format::Role::Package>

=cut
