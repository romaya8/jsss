package Spreadsheet::JSSS::Worksheet;

use Moose;
use Carp       qw(croak);
use Encode     ();
use Path::Tiny ();
use Spreadsheet::JSSS::Column;
use Spreadsheet::JSSS::JSON;

has name  => (is => 'ro', isa => 'Str', required => 1);
has file  => (is => 'ro', isa => 'Str', required => 1);
has path  => (is => 'ro', isa => 'Str', required => 1);
has lines => (is => 'ro', isa => 'ArrayRef[Str]', lazy => 1, builder => '_build_lines');

has _parsed  => (is => 'ro', isa => 'HashRef', default => sub { {} });
has _changed => (is => 'ro', isa => 'HashRef', default => sub { {} });
has _header  => (is => 'ro', isa => 'HashRef', lazy => 1, builder => '_build_header');

sub _build_lines {
    my ($self) = @_;
    my $bytes = eval {Path::Tiny::path(Encode::encode('UTF-8', $self->path))->slurp_raw};
    croak "cannot read " . $self->path . ": $!" unless defined $bytes;
    return [$bytes =~ /([^\n]*\n|[^\n]+\z)/g];
}

sub line_count {scalar @{$_[0]->lines}}

# Parses one line: {value => ..., errors => [...]}. A line with an error
# that prevents decoding has no value.
sub parse_line {
    my ($self, $number) = @_;
    return $self->_parsed->{$number} //= do {
        my $raw = $self->_changed->{$number} // $self->lines->[$number - 1];
        my @errors;
        my $value;
        if ($raw !~ /\n\z/) {
            push @errors, 'missing line feed at the end of the file';
        }
        else {
            $raw =~ s/\n\z//;
        }
        if ($number == 1 && $raw =~ s/\A\xEF\xBB\xBF//) {
            push @errors, 'byte order mark';
        }
        if ($raw =~ /\r/) {
            push @errors, 'carriage return in line';
        }
        elsif (!length $raw) {
            push @errors, 'blank line';
        }
        else {
            my ($text, $error) = Spreadsheet::JSSS::JSON->decode_utf8($raw);
            if (!defined $text) {
                push @errors, $error;
            }
            elsif (!eval {$value = Spreadsheet::JSSS::JSON->decode($text); 1}) {
                (my $error = $@) =~ s/\n\z//;
                push @errors, $error;
                undef $value;
            }
            elsif (ref $value ne 'ARRAY') {
                push @errors, 'line is not a JSON array';
                undef $value;
            }
        }
        {value => $value, errors => \@errors};
    };
}

sub cells {
    my ($self, $number) = @_;
    return $self->parse_line($number)->{value};
}

sub _is_header {
    my ($cells) = @_;
    return ref $cells eq 'ARRAY' && @$cells && ref $cells->[0] eq 'HASH' && exists $cells->[0]{heading};
}

# Classifies the leading header rows. Lines that do not decode are skipped.
sub _build_header {
    my ($self) = @_;
    my (@header_lines, $definition_line);
    for my $number (1 .. $self->line_count) {
        my $cells = $self->cells($number) // next;
        last unless _is_header($cells);
        push @header_lines, $number;
        my $heading = $cells->[0]{heading};
        $definition_line //= $number
            if ref $heading eq 'Spreadsheet::JSSS::JSON::Number' && $heading->text eq '1';
    }
    my @columns;
    if (defined $definition_line) {
        my $cells = $self->cells($definition_line);
        @columns = map {Spreadsheet::JSSS::Column->new(index => $_, definition => $cells->[$_])} 0 .. $#$cells;
    }
    return {lines => \@header_lines, definition_line => $definition_line, columns => \@columns};
}

sub is_header_row {
    my ($self, $number) = @_;
    return _is_header($self->cells($number));
}

sub header_rows {
    my ($self) = @_;
    return [map {$self->row($_)} @{$self->_header->{lines}}];
}

sub definition_line {$_[0]->_header->{definition_line}}

sub columns {$_[0]->_header->{columns}}

sub is_typed {defined $_[0]->definition_line}

sub column {
    my ($self, $key) = @_;
    for my $column (@{$self->columns}) {
        return $column if ($column->name // '') eq $key || $column->letter eq $key;
    }
    return undef;
}

sub _plain {
    my ($value) = @_;
    my $ref = ref $value;
    return [map {_plain($_)} @$value] if $ref eq 'ARRAY';
    return {map {$_ => _plain($value->{$_})} keys %$value} if $ref eq 'HASH';
    return $value->value if $ref eq 'Spreadsheet::JSSS::JSON::Number';
    return $value;
}

sub row {
    my ($self, $number) = @_;
    my $cells = $self->cells($number);
    croak "line $number of " . $self->file . " is not a valid row" unless $cells;
    my $row = _plain($cells);
    my $width = $self->is_typed ? @{$self->columns} : 0;
    push @$row, undef while @$row && @$row < $width;
    return $row;
}

sub set_row {
    my ($self, $number, $cells) = @_;
    croak "line $number does not exist in " . $self->file if $number < 1 || $number > $self->line_count;
    my @cells    = @$cells;
    my $original = $self->cells($number);
    my $length   = $original ? scalar @$original : 0;
    pop @cells while @cells > $length && !defined $cells[-1];
    $self->_changed->{$number} = Encode::encode('UTF-8', Spreadsheet::JSSS::JSON->encode_canonical(\@cells) . "\n");
    delete $self->_parsed->{$number};
    return;
}

sub changed_lines {
    my ($self) = @_;
    my @lines = sort {$a <=> $b} grep {$self->_changed->{$_} ne $self->lines->[$_ - 1]} keys %{$self->_changed};
    return @lines;
}

# The file content with changed lines applied.
sub content {
    my ($self) = @_;
    return join '', map {$self->_changed->{$_ + 1} // $self->lines->[$_]} 0 .. $self->line_count - 1;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Worksheet - one worksheet file of a JSSS workbook

=head1 SYNOPSIS

    my $sheet = $workbook->worksheet('Products');
    my $price = $sheet->column('price');
    my $cells = $sheet->row(5);
    $sheet->set_row(5, [ 'A-100', 12, 1200 ]);
    my @changed = $sheet->changed_lines;

=head1 DESCRIPTION

Represents a JSON Lines worksheet file. Line numbers are 1-based and equal the
row numbers of the specification, counting title rows and the column
definition row. Lines are kept raw until they are changed, so untouched lines
stay byte-identical.

=head1 ATTRIBUTES

=over 4

=item name

Worksheet name from the index.

=item file

File name of the worksheet, relative to the workbook directory.

=item path

Path of the worksheet file.

=item lines

Array reference of the raw lines as read, bytes including the line feed.
Read on first use; croaks if the file cannot be read.

=back

=head1 METHODS

=head2 line_count

Number of lines in the file.

=head2 parse_line

    my $parsed = $sheet->parse_line($line_number);
    # {value => [...], errors => ['blank line']}

Decodes one line and returns the problems of the line as a whole: a byte order mark,
invalid UTF-8, a carriage return, a blank line, a missing final line feed,
invalid JSON or a value that is not an array. C<value> is the decoded array,
or C<undef> if the line cannot be decoded. Results are cached.

=head2 cells

    my $cells = $sheet->cells($line_number);

The decoded array of a line, as L<Spreadsheet::JSSS::JSON/decode> returns it,
or C<undef> if the line cannot be decoded.

=head2 is_header_row

True if the line decodes to an array whose first cell is an object with a
C<heading> property.

=head2 definition_line

Line number of the column definition row, or C<undef>.

=head2 header_rows

Returns the title rows and the column definition row, in file order.

=head2 columns

Returns an array reference of L<Spreadsheet::JSSS::Column> objects. The array
is empty for a headerless worksheet.

=head2 column

    my $column = $sheet->column($name_or_letter);

Returns the column with this name or column letter, or C<undef>.

=head2 is_typed

True if the worksheet has a column definition row.

=head2 row

    my $cells = $sheet->row($line_number);

Returns the cells of a line as an array reference of plain Perl values:
numbers as numbers, C<null> as C<undef>, booleans as L<JSON::PP::Boolean>,
overrides as hash references. In a typed worksheet, trailing cells that the
line omits are padded with C<undef>. A blank row (C<[]>) returns an empty
array reference. Croaks if the line cannot be decoded.

=head2 set_row

    $sheet->set_row($line_number, \@cells);

Replaces a row. The line is marked as changed and stored in canonical
serialization (RFC 8785). The row keeps the cell count of the original line
and grows only up to its last defined cell; trailing C<undef> cells beyond
the original length are dropped. Nothing is written until
L<Spreadsheet::JSSS::Workbook/save>.

=head2 changed_lines

Returns the numbers of the lines whose text C<set_row> changed. A row set to
its current canonical text does not count.

=head2 content

The file content with the changed lines applied, as bytes.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Workbook>, L<Spreadsheet::JSSS::Column>

=cut
