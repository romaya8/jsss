package Spreadsheet::JSSS::Format::XLSX;

use Moose;
use Encode qw(encode);
use File::Basename qw(dirname);
use XML::LibXML qw(:libxml);
use XML::LibXML::Reader;
use Spreadsheet::JSSS::Convert::Formula;
use Spreadsheet::JSSS::Convert::NumberFormat;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::JSON;

extends 'Spreadsheet::JSSS::Format';
with 'Spreadsheet::JSSS::Format::Role::Package', 'Spreadsheet::JSSS::Format::Role::Reader',
    'Spreadsheet::JSSS::Format::Role::Writer';

# Relationships by part name.
has _rels_cache => (is => 'ro', default => sub { {} });

sub suffix      {'.xlsx'}
sub description {'Office Open XML spreadsheet'}
sub max_export_formula {8192}

my $NF = 'Spreadsheet::JSSS::Convert::NumberFormat';
my $MAX_COLUMNS = 16_384;    # the XLSX grid
my $S  = 'Spreadsheet::JSSS::Convert::Sheet';
# Relationship namespaces of transitional and strict OOXML.
my @R = ('http://schemas.openxmlformats.org/officeDocument/2006/relationships',
    'http://purl.oclc.org/ooxml/officeDocument/relationships');

# Worksheet-wide losses in report order.
my @FEATURES = ('chart', 'drawing', 'image', 'embedded object', 'pivot table', 'macros',
    'external data connection', 'conditional formatting', 'data validation', 'visual formatting');

# Elements by local name, whatever the namespace (transitional or strict).
sub _all {
    my ($node, $name) = @_;
    return $node->findnodes(qq{.//*[local-name()="$name"]});
}

sub _child {
    my ($node, $name) = @_;
    my ($child) = $node->findnodes(qq{*[local-name()="$name"]});
    return $child;
}

# Relationships of a part: Id => [type suffix, part name].
sub _rels {
    my ($self, $part) = @_;
    # Parts may be referred to many times; their relationships are read once.
    return $self->_rels_cache->{$part} //= $self->_read_rels($part);
}

sub _read_rels {
    my ($self, $part) = @_;
    my $name = $part eq '' ? '_rels/.rels' : dirname($part) . '/_rels/' . ($part =~ s{.*/}{}r) . '.rels';
    $name =~ s{\A\./}{};
    return {} unless $self->zip_member($name);
    my %rels;
    for my $rel (_all($self->xml_part($name), 'Relationship')) {
        next if ($rel->getAttribute('TargetMode') // '') eq 'External';
        my $target = $rel->getAttribute('Target') // next;
        my @segments;
        for my $segment (split m{/}, $target =~ m{\A/} ? $target : dirname($part) . "/$target") {
            next if $segment eq '.' || $segment eq '';
            if ($segment eq '..' && @segments && $segments[-1] ne '..') {pop @segments}
            else                                                       {push @segments, $segment}
        }
        $rels{$rel->getAttribute('Id')} = [($rel->getAttribute('Type') // '') =~ s{.*/}{}r, join '/', @segments];
    }
    return \%rels;
}

sub read_sheets {
    my ($self) = @_;
    my $part   = $self->_root_part;
    my $book   = $self->xml_part($part);
    my @entries = _all($book, 'sheet');
    $self->check_worksheets(scalar @entries);
    my $rels   = $self->_rels($part);
    my ($pr)   = _all($book, 'workbookPr');
    my $d1904  = $pr && ($pr->getAttribute('date1904') // '') =~ /\A(?:1|true)\z/;
    my %styles = $self->_styles($rels);
    my $strings = $self->_strings($rels);
    my @global;
    push @global, 'macros' if grep {$_->fileName =~ /vbaProject\.bin\z/i} $self->zip_members;
    push @global, 'external data connection'
        if grep {$_->[0] =~ /\A(?:externalLink|connections)\z/} values %$rels;
    my (@sheets, %read);
    for my $entry (@entries) {
        my $name = $entry->getAttribute('name') // $self->fail('worksheet without a name');
        $self->check_name($name);
        my ($id) = grep {defined} map {$entry->getAttributeNS($_, 'id')} @R;
        my $rel = $rels->{$id // ''} or $self->fail("no part for worksheet $name");
        my $sheet = $S->new(name => $name, file => $self->path);
        my %features = map {$_ => 1} @sheets ? () : @global;
        if ($rel->[0] eq 'worksheet') {
            $self->fail("worksheet part $rel->[1] used by more than one worksheet") if $read{$rel->[1]}++;
            $self->_read_sheet($sheet, $rel->[1], \%styles, $strings, $d1904, \%features);
        }
        elsif ($rel->[0] eq 'chartsheet') {
            $features{chart} = 1;
        }
        else {
            # Dialog and macro sheets.
            $features{macros} = 1;
        }
        my @cell_losses = @{$sheet->losses};
        @{$sheet->losses} = ();
        $sheet->loss("$_ not converted") for grep {$features{$_}} @FEATURES;
        push @{$sheet->losses}, @cell_losses;
        push @sheets, $sheet;
    }
    $self->fail('no worksheets') unless @sheets;
    return \@sheets;
}

sub _root_part {
    my ($self) = @_;
    my $rels = $self->_rels('');
    my ($main) = grep {$_->[0] eq 'officeDocument'} values %$rels;
    return $main ? $main->[1] : 'xl/workbook.xml';
}

sub _styles {
    my ($self, $rels) = @_;
    my ($rel) = grep {$_->[0] eq 'styles'} values %$rels;
    return (xf => []) unless $rel;
    my $doc = $self->xml_part($rel->[1]);
    my %codes = map {$_->getAttribute('numFmtId') => $_->getAttribute('formatCode')} _all($doc, 'numFmt');
    my ($xfs) = _all($doc, 'cellXfs');
    my @xf;
    for my $xf ($xfs ? $xfs->findnodes('*[local-name()="xf"]') : ()) {
        my $id   = $xf->getAttribute('numFmtId') // 0;
        my $code = $codes{$id} // $NF->builtin($id) // 'General';
        $self->check_format($code);
        my $visual = grep {($xf->getAttribute($_) // 0) != 0} qw(fontId fillId borderId);
        my $align  = _child($xf, 'alignment');
        $visual ||= $align && grep {$_->nodeType == XML_ATTRIBUTE_NODE} $align->attributes;
        push @xf, {code => $code, facts => $self->format_facts($code), visual => $visual ? 1 : 0};
    }
    return (xf => \@xf);
}

sub _strings {
    my ($self, $rels) = @_;
    my ($rel) = grep {$_->[0] eq 'sharedStrings'} values %$rels;
    return [] unless $rel;
    my $reader = $self->xml_reader($rel->[1]);
    my @strings;
    my $status = eval {$reader->read} // -1;
    while ($status > 0) {
        if ($reader->nodeType == XML_READER_TYPE_ELEMENT && $reader->localName eq 'si') {
            $self->fail('more than ' . $self->max_cells . ' shared strings') if @strings >= $self->max_cells;
            push @strings, _text($self->copy_element($reader, $rel->[1]));
        }
        $status = eval {$reader->read} // -1;
    }
    $self->fail("malformed XML in $rel->[1]") if $status < 0;
    return \@strings;
}

# Text of an si or is element: t, or the t of each run; phonetic runs out.
sub _text {
    my ($node) = @_;
    return join '', map {$_->textContent} $node->findnodes('*[local-name()="t"] | *[local-name()="r"]/*[local-name()="t"]');
}

sub _read_sheet {
    my ($self, $sheet, $part, $styles, $strings, $d1904, $features) = @_;
    my @at;    # cell losses: row, column, message
    my $rels = $self->_rels($part);
    for my $rel (values %$rels) {
        my $type = $rel->[0];
        if ($type eq 'drawing') {
            my @inner = map {$_->[0]} values %{$self->_rels($rel->[1])};
            $features->{chart} = 1 if grep {$_ eq 'chart'} @inner;
            $features->{image} = 1 if grep {$_ eq 'image'} @inner;
            $features->{drawing} = 1 unless grep {/\A(?:chart|image)\z/} @inner;
        }
        elsif ($type eq 'comments') {
            for my $comment (_all($self->xml_part($rel->[1]), 'comment')) {
                my ($letters, $r) = ($comment->getAttribute('ref') // '') =~ /\A([A-Z]+)([1-9][0-9]*)\z/ or next;
                $self->count_cells(1);
                push @at, [$self->_position($letters, $r, $part), 'comment not converted'];
            }
        }
        elsif ($type =~ /\A(?:pivotTable)\z/) {$features->{'pivot table'} = 1}
        elsif ($type =~ /\A(?:oleObject|package)\z/) {$features->{'embedded object'} = 1}
    }
    my (%shared, @merged);
    my $reader = $self->xml_reader($part);
    my ($row, $column) = (-1, -1);
    while (1) {
        my $status = eval {$reader->read} // -1;
        $self->fail("malformed XML in $part") if $status < 0;
        last unless $status;
        next unless $reader->nodeType == XML_READER_TYPE_ELEMENT;
        my $name = $reader->localName;
        if ($name eq 'row') {
            my $r = $reader->getAttribute('r');
            $self->fail('invalid row number ' . $S->short($r) . " in $part") if defined $r && $r !~ /\A[1-9][0-9]*\z/;
            $row    = defined $r ? $r - 1 : $row + 1;
            $column = -1;
            $self->fail('more than ' . $self->max_rows . " rows in $part") if $row >= $self->max_rows;
        }
        elsif ($name eq 'c') {
            my $node = $self->copy_element($reader, $part);
            my $ref = $node->getAttribute('r');
            if (!defined $ref) {
                $self->fail("cell outside a row in $part") if $row < 0;
                $column++;
            }
            elsif (my ($letters, $r) = $ref =~ /\A([A-Z]+)([1-9][0-9]*)\z/) {
                ($row, $column) = $self->_position($letters, $r, $part);
            }
            else {
                $self->fail('invalid cell reference ' . $S->short($ref) . " in $part");
            }
            $self->fail('more than ' . $self->max_columns . " columns in $part") if $column >= $self->max_columns;
            $self->fail('more than ' . $self->max_rows . " rows in $part") if $row >= $self->max_rows;
            my $style = $node->getAttribute('s') // 0;
            $self->fail('invalid style index ' . $S->short($style) . " in $part") unless $style =~ /\A[0-9]{1,9}\z/;
            my $xf = $styles->{xf}[$style];
            $features->{'visual formatting'} = 1 if $xf && $xf->{visual};
            my %cell = $self->_cell($node, $row, $column, $xf, $strings, $d1904, \%shared) or next;
            if (defined $cell{uncached}) {
                $self->count_cells(1);
                push @at, [$row, $column, 'formula ' . $S->short($cell{uncached}) . ' without cached value, imported as null'];
                next;
            }
            if (defined(my $offset = delete $cell{offset})) {
                $self->count_cells(1);
                push @at, [$row, $column, "time zone offset $offset not converted, local time kept"];
            }
            $self->count_cells(1);
            $sheet->set($row, $column, %cell);
        }
        elsif ($name eq 'col') {
            # A column range counts as a cell, which bounds their number.
            $self->count_cells(1);
            my ($min, $max) = map {$reader->getAttribute($_) // ''} qw(min max);
            $self->fail('invalid column range ' . $S->short("$min:$max") . " in $part")
                unless $min =~ /\A[1-9][0-9]{0,4}\z/ && $max =~ /\A[1-9][0-9]{0,4}\z/ && $min <= $max && $max <= $MAX_COLUMNS;
            my $width = $self->_width($reader->getAttribute('width'));
            $sheet->add_widths($min - 1, $max - 1, $width) if defined $width;
        }
        elsif ($name eq 'sheetFormatPr') {
            my $width = $self->_width($reader->getAttribute('defaultColWidth'));
            $sheet->default_width($width) if defined $width;
        }
        elsif ($name eq 'mergeCell') {
            $self->count_cells(1);
            push @merged, $reader->getAttribute('ref') // '';
        }
        elsif ($name eq 'conditionalFormatting') {
            $features->{'conditional formatting'} = 1;
        }
        elsif ($name eq 'dataValidation') {
            $features->{'data validation'} = 1;
        }
    }
    for my $range (@merged) {
        my ($letters, $r, $last, $last_r) = $range =~ /\A([A-Z]+)([1-9][0-9]*):([A-Z]+)([1-9][0-9]*)\z/ or next;
        my @first = $self->_position($letters, $r, $part);
        $self->_position($last, $last_r, $part);
        push @at, [@first, "merged cells $range not converted, value kept"];
    }
    my @losses = sort {$a->[0] <=> $b->[0] || $a->[1] <=> $b->[1]} @at;
    $sheet->loss($_->[2], $S->address($_->[0], $_->[1])) for @losses;
    return;
}

# A column width attribute as a number, undef if absent; a value this
# reader cannot read gives 0, a width that import reports as not converted.
sub _width {
    my ($self, $width) = @_;
    return undef unless defined $width;
    return $width =~ /\A[0-9]{1,15}(?:\.[0-9]{1,15})?\z/ ? 0 + $width : 0;
}

# Row and column of an A1 reference within the limits.
sub _position {
    my ($self, $letters, $r, $part) = @_;
    my $column = $S->column_number($letters);
    $self->fail('more than ' . $self->max_columns . " columns in $part") if $column >= $self->max_columns;
    $self->fail('more than ' . $self->max_rows . " rows in $part") if $r > $self->max_rows;
    return ($r - 1, $column);
}

sub _cell {
    my ($self, $node, $row, $column, $xf, $strings, $d1904, $shared) = @_;
    my $type = $node->getAttribute('t') // 'n';
    my $f    = _child($node, 'f');
    my $v    = _child($node, 'v');
    my $where = $S->address($row, $column);
    my $formula;
    if ($f) {
        my $text = $f->textContent;
        $self->check_formula($text, $where);
        if (($f->getAttribute('t') // '') eq 'shared' && defined(my $si = $f->getAttribute('si')) && !length $text) {
            if (my $master = $shared->{$si}) {
                $self->count_text(length $master->[0]);
                $text = Spreadsheet::JSSS::Convert::Formula->shift_a1($master->[0], $row - $master->[1], $column - $master->[2]);
            }
        }
        else {
            $self->count_text(length $text);
            $shared->{$f->getAttribute('si')} = [$text, $row, $column]
                if ($f->getAttribute('t') // '') eq 'shared' && defined $f->getAttribute('si');
        }
        $formula = $text if length $text;
    }
    my %cell;
    if ($type eq 'inlineStr') {
        my $is = _child($node, 'is') or return;
        %cell = (kind => 'string', value => _text($is));
        $self->count_text(length $cell{value});
    }
    else {
        # A formula without cached value, as some generators write it.
        return defined $formula ? (uncached => $formula) : () unless $v;
        my $value = $v->textContent;
        if ($type eq 's') {
            $self->fail('shared string ' . $S->short($value) . ' missing') unless $value =~ /\A[0-9]+\z/ && defined $strings->[$value];
            $self->count_text(length $strings->[$value]);
            %cell = (kind => 'string', value => $strings->[$value]);
        }
        elsif ($type eq 'str') {
            $self->count_text(length $value);
            %cell = (kind => 'string', value => $value);
        }
        elsif ($type eq 'b') {
            %cell = (kind => 'boolean', value => $value ? 1 : 0);
        }
        elsif ($type eq 'e') {
            $self->count_text(length $value);
            %cell = (kind => 'error', value => $value);
        }
        elsif ($type eq 'd') {
            my $time = qr/[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?/;
            my ($date, $at, $clock, $offset)
                = $value =~ /\A(?:([0-9]{4}-[0-9]{2}-[0-9]{2})(?:T($time))?|($time))(?:Z|([-+][0-9]{2}:[0-9]{2}))?\z/
                or $self->fail('invalid date ' . $S->short($value) . " in cell $where");
            $self->check_date_time($value, $where, $date, $at // $clock);
            $self->count_text(length $value);
            %cell = defined $clock ? (kind => 'time', value => $clock)
                : defined $at      ? (kind => 'datetime', value => "${date}T$at")
                :                    (kind => 'date', value => $date);
            $cell{offset} = $offset if defined $offset;
        }
        else {
            my $number = $self->number($value) // $self->fail('invalid number ' . $S->short($value) . " in cell $where");
            my $facts = $xf ? $xf->{facts} : {};
            my @date  = $facts->{date} ? $NF->serial_to_iso($number, $d1904, $facts->{date}) : ();
            %cell = @date ? (kind => $date[0], value => $date[1])
                : (kind => 'number', value => Spreadsheet::JSSS::JSON::format_number($number), %$facts);
            delete @cell{qw(date duration text)};
        }
    }
    $cell{code}    = $xf->{code} if $xf && $xf->{code} ne 'General';
    $cell{formula} = $formula    if defined $formula;
    return %cell;
}

sub write_sheets {
    my ($self, $sheets, $file) = @_;
    require Excel::Writer::XLSX;
    my $book = Excel::Writer::XLSX->new(encode('UTF-8', $file)) or die "cannot write $file\n";
    my %formats;
    for my $sheet (@$sheets) {
        $self->fail('more than 1048576 rows in worksheet ' . $sheet->name) if $sheet->rows > 1_048_576;
        $self->fail('more than 16384 columns in worksheet ' . $sheet->name) if $sheet->columns > 16_384;
        my $out = eval {$book->add_worksheet($sheet->name)}
            or $self->fail('worksheet name ' . $sheet->name . ' is not allowed in XLSX');
        $out->set_column($_->[0], $_->[1], $self->writer_width($_->[2])) for @{$sheet->width_ranges};
        for my $key (sort {my @a = split /,/, $a; my @b = split /,/, $b; $a[0] <=> $b[0] || $a[1] <=> $b[1]}
            keys %{$sheet->cells})
        {
            my ($row, $column) = split /,/, $key;
            my $cell   = $sheet->cells->{$key};
            my $format = defined $cell->{code} ? $formats{$cell->{code}} //= $book->add_format(num_format => $cell->{code}) : undef;
            my ($kind, $value) = @$cell{qw(kind value)};
            my $status;
            if (defined $cell->{formula}) {
                $status = $out->write_formula($row, $column, "=$cell->{formula}", $format, $value);
            }
            elsif ($kind eq 'string') {
                $status = $out->write_string($row, $column, $value, $format);
            }
            elsif ($kind eq 'number') {
                $status = $out->write_number($row, $column, $value, $format);
            }
            elsif ($kind eq 'boolean') {
                $status = $out->write_boolean($row, $column, $value, $format);
            }
            else {
                # Spreadsheet dates start at 1900-01-01; the writer would
                # store an earlier one as text.
                $self->fail("date $value outside the XLSX date range in cell " . $S->address($row, $column)
                        . ' of worksheet ' . $sheet->name)
                    if $kind ne 'time' && ($value !~ /\A[0-9]{4}-/ || $value lt '1900-01-01');
                my $iso = $kind eq 'date' ? "${value}T" : $kind eq 'time' ? "T$value" : $value;
                $status = $out->write_date_time($row, $column, $iso, $format);
            }
            $self->fail('text longer than XLSX allows in cell ' . $S->address($row, $column) . ' of worksheet ' . $sheet->name)
                if ($status // 0) == -3;
            $self->fail('cannot write cell ' . $S->address($row, $column) . ' of worksheet ' . $sheet->name)
                if ($status // 0) < 0;
        }
    }
    $book->close or die "cannot write $file\n";
    return [];
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::XLSX - Office Open XML spreadsheets

=head1 SYNOPSIS

    jsss convert inventory.xlsx inventory.jsss
    jsss convert inventory.jsss inventory.xlsx

=head1 DESCRIPTION

The C<.xlsx> format. Import reads the package parts directly with
L<Spreadsheet::JSSS::Format::Role::Package>: shared strings, number formats
of the cell styles, the C<date1904> date system, boolean and error cells,
and shared formulas, which Excel writes for a filled-down column as one
formula and references to it. Worksheets are read with a pull parser. The
parts also show what cannot be converted: comments, merged cells, drawings,
charts, images, embedded objects, pivot tables, conditional formatting,
data validation, macros, external links and cell styles beyond number
formats.

Export writes with L<Excel::Writer::XLSX>: numbers as numbers with their
format code, dates and times as date cells, formulas with their cached
results.

=head1 METHODS

=head2 read_sheets

The worksheets of the file, as L<Spreadsheet::JSSS::Format::Role::Reader> defines.

=head2 write_sheets

Writes the worksheets to an XLSX file, as L<Spreadsheet::JSSS::Format::Role::Writer> defines.

=head2 max_export_formula

8192, the longest formula Excel holds.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format>, F<docs/jsss/conversion.md>

=cut
