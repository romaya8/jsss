package Spreadsheet::JSSS::Format::Role::Package;

use Moose::Role;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);
use Encode       qw(decode encode);
use XML::LibXML;
use XML::LibXML::Reader;

has _zip      => (is => 'ro', lazy => 1, builder => '_build_zip');
has _inflated => (is => 'rw', isa => 'Int', default => 0);
# Members by name, the first of a name as Archive::Zip's memberNamed finds
# it; memberNamed itself searches the list.
has _members => (is => 'ro', lazy => 1, default => sub {
    my %members;
    $members{$_->fileName} //= $_ for $_[0]->_zip->members;
    return \%members;
});

my %XML_OPTIONS = (no_network => 1, expand_entities => 0, load_ext_dtd => 0, huge => 0, no_cdata => 0);

sub _build_zip {
    my ($self) = @_;
    $self->_check_directory;
    my $zip = Archive::Zip->new;
    my $status = do {
        local $Archive::Zip::ErrorHandler = sub { };
        $zip->read(encode('UTF-8', $self->path));
    };
    $self->fail('not a ZIP file') unless $status == AZ_OK;
    $self->fail('more than ' . $self->max_entries . ' ZIP entries') if $zip->numberOfMembers > $self->max_entries;
    for my $member ($zip->members) {
        $self->fail('encrypted ZIP entry ' . $member->fileName) if $member->isEncrypted;
    }
    return $zip;
}

# Checks the file size and walks the central directory before Archive::Zip
# reads it, because it keeps an object of a few KiB per entry. The walk
# finds the directory as Archive::Zip 1.68 does (the last end record, a
# ZIP64 end record only if its locator, position and size agree, else the
# 32-bit end record) and requires what Archive::Zip does not: a directory
# header signature on every entry and an end exactly at the end record.
sub _check_directory {
    my ($self) = @_;
    my $invalid = sub {$self->fail('not a ZIP file')};
    open my $fh, '<:raw', encode('UTF-8', $self->path) or $invalid->();
    my $size = -s $fh;
    $self->fail('ZIP file larger than ' . $self->max_zip_bytes . ' bytes') if $size > $self->max_zip_bytes;
    my $read = sub {
        my ($position, $length) = @_;
        my $bytes;
        return undef unless $position >= 0 && seek($fh, $position, 0) && read($fh, $bytes, $length) == $length;
        return $bytes;
    };
    my $tail_length = $size < 32_768 ? $size : 32_768;
    my $tail = $read->($size - $tail_length, $tail_length) // $invalid->();
    my $at   = rindex $tail, "PK\x05\x06";
    $invalid->() if $at < 0;
    my $end = $size - $tail_length + $at;
    my $record = $read->($end, 22) // $invalid->();
    my ($directory_size) = unpack 'V', substr($record, 12, 4);
    my $zip64 = 0;
    my $locator = $read->($end - 20, 20);
    if (defined $locator && substr($locator, 0, 4) eq "PK\x06\x07") {
        my $position = unpack 'Q<', substr($locator, 8, 8);
        my $zip64_record = $position <= $end - 20 - 56 ? $read->($position, 56) : undef;
        if (defined $zip64_record && substr($zip64_record, 0, 4) eq "PK\x06\x06"
            && $position + 12 + unpack('Q<', substr($zip64_record, 4, 8)) == $end - 20)
        {
            ($zip64, $end, $directory_size) = (1, $position, unpack 'Q<', substr($zip64_record, 40, 8));
        }
    }
    $invalid->() if !$zip64 && grep {$_ == 0xFFFF} unpack 'vvvv', substr($record, 4, 8);
    $invalid->() if !$zip64 && $directory_size == 0xFFFF_FFFF;
    my $position = $end - $directory_size;
    my $entries  = 0;
    while ($position != $end) {
        my $header = $read->($position, 46);
        $invalid->() unless defined $header && substr($header, 0, 4) eq "PK\x01\x02";
        $self->fail('more than ' . $self->max_entries . ' ZIP entries') if ++$entries > $self->max_entries;
        my ($name, $extra, $comment) = unpack 'vvv', substr($header, 28, 6);
        $position += 46 + $name + $extra + $comment;
        $invalid->() if $position > $end;
    }
    close $fh;
    return;
}

sub zip_members {$_[0]->_zip->members}

sub zip_member {
    my ($self, $name) = @_;
    return $self->_members->{$name};
}

# Inflates one entry, counting the bytes actually produced: ZIP headers may
# understate them.
sub inflate {
    my ($self, $member) = @_;
    my $name = $member->fileName;
    $member->desiredCompressionMethod(COMPRESSION_STORED);
    local $Archive::Zip::ErrorHandler = sub { };
    $member->rewindData == AZ_OK or $self->fail("cannot read ZIP entry $name");
    my $data = '';
    while (!$member->readIsDone) {
        my ($chunk, $status) = $member->readChunk(8192);
        $self->fail("cannot read ZIP entry $name") unless $status == AZ_OK || $status == AZ_STREAM_END;
        $data .= $$chunk;
        $self->_inflated($self->_inflated + length $$chunk);
        $self->fail("ZIP entry $name inflates to more than " . $self->max_entry_bytes . ' bytes')
            if length $data > $self->max_entry_bytes;
        $self->fail('ZIP entries inflate to more than ' . $self->max_total_bytes . ' bytes')
            if $self->_inflated > $self->max_total_bytes;
    }
    $member->endRead;
    return $data;
}

sub part {
    my ($self, $name) = @_;
    my $member = $self->zip_member($name) // return undef;
    return $self->inflate($member);
}

sub xml_part {
    my ($self, $name, $nodes) = @_;
    my $content = $self->part($name) // $self->fail("missing part $name");
    $self->fail("XML part $name larger than " . $self->max_dom_bytes . ' bytes to read as a whole')
        if length $content > $self->max_dom_bytes;
    my $reader = $self->_reader($name, $content);
    my $doc = XML::LibXML::Document->new('1.0', 'UTF-8');
    # libxml2 parses the rest of the part when the reader reaches the root's
    # end, so content after it fails in copy_element.
    $doc->setDocumentElement($self->copy_element($reader, $name, $nodes));
    return $doc;
}

# Copies the element the reader is on, node by node, so that an element of
# countless nodes fails before it is built. Elements, attributes and text
# count against max_nodes, together with $nodes if given (a counter shared
# by the elements of one row). Leaves the reader on the element's end.
sub copy_element {
    my ($self, $reader, $name, $nodes) = @_;
    my $count = 0;
    $nodes //= \$count;
    my $charge = sub {
        $$nodes += $_[0];
        $self->fail('more than ' . $self->max_nodes . " XML nodes in $name") if $$nodes > $self->max_nodes;
    };
    $charge->(1 + $reader->attributeCount);
    my $root = $reader->copyCurrentNode(0);
    return $root if $reader->isEmptyElement;
    my $depth  = $reader->depth;
    my @open   = ($root);
    my $status = eval {$reader->read} // -1;
    while ($status > 0 && $reader->depth > $depth) {
        my $type = $reader->nodeType;
        if ($type == XML_READER_TYPE_ELEMENT) {
            $charge->(1 + $reader->attributeCount);
            my $element = $reader->copyCurrentNode(0);
            $open[-1]->appendChild($element);
            push @open, $element unless $reader->isEmptyElement;
        }
        elsif ($type == XML_READER_TYPE_END_ELEMENT) {
            pop @open;
        }
        elsif ($type == XML_READER_TYPE_TEXT || $type == XML_READER_TYPE_CDATA
            || $type == XML_READER_TYPE_SIGNIFICANT_WHITESPACE || $type == XML_READER_TYPE_WHITESPACE) {
            $charge->(1);
            $open[-1]->appendText($reader->value);
        }
        $status = eval {$reader->read} // -1;
    }
    $self->fail("malformed XML in $name") if $status < 0;
    return $root;
}

# A pull parser positioned on the root element, for parts too large for a
# DOM. Callers read on with $reader->read and check for undef or errors.
sub xml_reader {
    my ($self, $name) = @_;
    return $self->_reader($name, $self->part($name) // $self->fail("missing part $name"));
}

sub _reader {
    my ($self, $name, $content) = @_;
    my $reader = XML::LibXML::Reader->new(string => $content, %XML_OPTIONS)
        or $self->fail("malformed XML in $name");
    while (1) {
        my $status = eval {$reader->read} // -1;
        $self->fail("malformed XML in $name") if $status < 1;
        $self->fail("document type declaration in $name") if $reader->nodeType == XML_READER_TYPE_DOCUMENT_TYPE;
        return $reader if $reader->nodeType == XML_READER_TYPE_ELEMENT;
    }
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::Role::Package - bounded reading of ZIP containers and XML parts

=head1 SYNOPSIS

    package Spreadsheet::JSSS::Format::XLSX;
    use Moose;
    extends 'Spreadsheet::JSSS::Format';
    with 'Spreadsheet::JSSS::Format::Role::Package';

    my $doc = $self->xml_part('xl/workbook.xml');

=head1 DESCRIPTION

XLSX, ODS and JSSS archives are ZIP containers from untrusted sources. This
role reads them within the resource limits of L<Spreadsheet::JSSS::Format>:

=over 4

=item *

The container file may be at most C<max_zip_bytes> long and may have at
most C<max_entries> entries, none encrypted. Entries are counted in the
central directory before L<Archive::Zip> reads it.

=item *

Entries are inflated in chunks and the bytes produced are counted, because
the sizes in ZIP headers can be forged. One entry may inflate to at most
C<max_entry_bytes>, all entries read together to at most
C<max_total_bytes>.

=item *

XML is parsed without network access, entity expansion or external DTDs,
and a part with a document type declaration is rejected.

=back

Every breach ends with L<Spreadsheet::JSSS::Format/fail>.

=head1 METHODS

=head2 zip_members, zip_member

    my @members = $format->zip_members;
    my $member  = $format->zip_member($name);

The L<Archive::Zip::Member> objects of the container, or the one named
C<$name>, or C<undef>.

=head2 inflate

    my $bytes = $format->inflate($member);

The content of an entry, within the limits.

=head2 part

    my $bytes = $format->part($name);

The content of the entry C<$name>, or C<undef> if there is none.

=head2 xml_part

    my $doc = $format->xml_part($name);
    my $other = $format->xml_part($other_name, \$nodes);

The part parsed as an L<XML::LibXML::Document>. A missing or malformed part
fails, and so does a part of more than C<max_dom_bytes> inflated bytes or
C<max_nodes> nodes, counted together with C<$nodes> if given, as in
L</copy_element>.

=head2 copy_element

    my $node = $format->copy_element($reader, $part);
    my $cell = $format->copy_element($reader, $part, \$nodes);

Copies the element the reader is on, with its descendants, as an
L<XML::LibXML::Element>, and leaves the reader on the element's end. The
copy is built one node at a time: elements, attributes and text count
against C<max_nodes>, so an element of countless nodes fails before it is
built. Several elements share one count through C<$nodes>, as the cells of
an ODS row do.

=head2 xml_reader

    my $reader = $format->xml_reader($name);

An L<XML::LibXML::Reader> on the part, positioned on its root element, for
large parts such as worksheets.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format>, F<docs/jsss/conversion.md>

=cut
