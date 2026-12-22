package Spreadsheet::JSSS::Format::ODS;

use Moose;
use XML::LibXML;
use XML::LibXML::Reader;
use Spreadsheet::JSSS::Convert::Formula;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::JSON;

extends 'Spreadsheet::JSSS::Format';
with 'Spreadsheet::JSSS::Format::Role::Package', 'Spreadsheet::JSSS::Format::Role::Reader';

sub suffix      {'.ods'}
sub description {'OpenDocument spreadsheet'}

my $S  = 'Spreadsheet::JSSS::Convert::Sheet';

my %NS = (
    office   => 'urn:oasis:names:tc:opendocument:xmlns:office:1.0',
    table    => 'urn:oasis:names:tc:opendocument:xmlns:table:1.0',
    text     => 'urn:oasis:names:tc:opendocument:xmlns:text:1.0',
    style    => 'urn:oasis:names:tc:opendocument:xmlns:style:1.0',
    number   => 'urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0',
    fo       => 'urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0',
    draw     => 'urn:oasis:names:tc:opendocument:xmlns:drawing:1.0',
    xlink    => 'http://www.w3.org/1999/xlink',
    calcext  => 'urn:org:documentfoundation:names:experimental:calc:xmlns:calcext:1.0',
    manifest => 'urn:oasis:names:tc:opendocument:xmlns:manifest:1.0',
);
my %PREFIX = reverse %NS;

# Worksheet-wide losses in report order, as in Format::XLSX.
my @FEATURES = ('chart', 'drawing', 'image', 'embedded object', 'pivot table', 'macros',
    'external data connection', 'conditional formatting', 'data validation', 'visual formatting');

# Cell style properties that show as visual formatting when they differ from
# the default cell style, and values that show nothing.
my @VISUAL = qw(fo:font-weight fo:font-style style:text-underline-style style:text-line-through-style fo:color
    fo:font-size style:font-name fo:background-color fo:border fo:border-top fo:border-bottom fo:border-left
    fo:border-right style:diagonal-tl-br style:diagonal-bl-tr fo:text-align style:vertical-align fo:wrap-option
    style:rotation-angle);
my %IS_VISUAL = map {$_ => 1} @VISUAL;
my %NEUTRAL = map {$_ => 1} qw(none transparent normal auto automatic start no-wrap 0 false);

sub _attr {
    my ($node, $prefix, $name) = @_;
    return $node->getAttributeNS($NS{$prefix}, $name);
}

# A repeat or span count: a positive integer, 1 if absent.
sub _repeat {
    my ($self, $sheet, $node, $name, $what) = @_;
    my $count = _attr($node, 'table', $name) // return 1;
    $self->fail('invalid ' . ($what // 'repeat') . ' count ' . $S->short($count) . ' in worksheet ' . $sheet->{sheet}->name)
        unless $count =~ /\A[1-9][0-9]*\z/;
    return $count;
}

sub _xpc {
    my $xpc = XML::LibXML::XPathContext->new;
    $xpc->registerNs($_, $NS{$_}) for keys %NS;
    return $xpc;
}
my $XPC = _xpc();

sub read_sheets {
    my ($self) = @_;
    my $state = {styles => {}, data => {}, charts => {}, sheets => [], by_name => {}, global => {}, pivot_nodes => 0};
    $self->fail('not an ODS file: no content.xml') unless $self->zip_member('content.xml');
    if ($self->zip_member('META-INF/manifest.xml')) {
        for my $entry ($XPC->findnodes('//manifest:file-entry', $self->xml_part('META-INF/manifest.xml'))) {
            next unless (_attr($entry, 'manifest', 'media-type') // '') eq 'application/vnd.oasis.opendocument.chart';
            (my $path = _attr($entry, 'manifest', 'full-path') // '') =~ s{/\z}{};
            $state->{charts}{$path} = 1;
        }
    }
    $state->{global}{macros} = 1 if grep {$_->fileName =~ m{\A(?:Basic|Scripts)/}} $self->zip_members;
    # Styles of styles.xml and the automatic styles of content.xml share one
    # node budget.
    $state->{style_nodes} = 0;
    $self->_styles($state, $self->xml_part('styles.xml', \$state->{style_nodes})->documentElement)
        if $self->zip_member('styles.xml');
    $self->_content($state);
    my @sheets = @{$state->{sheets}};
    $self->fail('no worksheets') unless @sheets;
    $sheets[0]{features}{$_} = 1 for keys %{$state->{global}};
    for my $entry (@sheets) {
        my $sheet = $entry->{sheet};
        $sheet->loss("$_ not converted") for grep {$entry->{features}{$_}} @FEATURES;
        $sheet->loss($_->[2], $S->address($_->[0], $_->[1]))
            for sort {$a->[0] <=> $b->[0] || $a->[1] <=> $b->[1]} @{$entry->{at}};
    }
    return [map {$_->{sheet}} @sheets];
}

# Elements of content.xml read as a whole; the rest is streamed.
my %CONSUME = map {$_ => 1} qw(office:automatic-styles table:table-column table:table-row table:shapes
    calcext:conditional-formats table:table-source table:data-pilot-tables table:dde-links table:database-ranges);

# Streams content.xml: styles and tables, one row at a time.
sub _content {
    my ($self, $state) = @_;
    my $reader = $self->xml_reader('content.xml');
    while (1) {
        my $status = eval {$reader->read} // -1;
        $self->fail('malformed XML in content.xml') if $status < 0;
        last unless $status;
        next unless $reader->nodeType == XML_READER_TYPE_ELEMENT;
        my $name = ($PREFIX{$reader->namespaceURI // ''} // '') . ':' . $reader->localName;
        my $sheet = $state->{sheets}[-1];
        if ($name eq 'table:table') {
            my $title = $reader->getAttributeNs('name', $NS{table}) // $self->fail('worksheet without a name');
            $self->check_name($title);
            $self->check_worksheets(@{$state->{sheets}} + 1);
            # Column definitions apply to their worksheet's rows only.
            delete $state->{sheets}[-1]{columns} if @{$state->{sheets}};
            push @{$state->{sheets}}, {
                sheet    => $S->new(name => $title, file => $self->path),
                features => {}, at => [], row => 0, columns => [],
            };
            $state->{by_name}{$title} //= $state->{sheets}[-1];
            next;
        }
        next unless $CONSUME{$name};
        if ($name eq 'table:table-row') {
            $self->_row($state, $sheet, $self->_row_node($reader, $sheet)) if $sheet;
            next;
        }
        # The schema allows one; each would resolve all styles again.
        $self->fail('more than one office:automatic-styles element in content.xml')
            if $name eq 'office:automatic-styles' && $state->{automatic_styles}++;
        my $node = $self->copy_element($reader, 'content.xml',
              $name eq 'office:automatic-styles' ? \$state->{style_nodes}
            : $name eq 'table:data-pilot-tables' ? \$state->{pivot_nodes}
            :                                      undef);
        if    ($name eq 'office:automatic-styles') {$self->_styles($state, $node)}
        elsif ($name eq 'table:data-pilot-tables') {$self->_pivots($state, $node)}
        elsif ($name eq 'table:dde-links') {$state->{global}{'external data connection'} = 1}
        elsif ($name eq 'table:database-ranges') {
            $state->{global}{'external data connection'} = 1
                if $XPC->findnodes('.//table:database-source-sql | .//table:database-source-table | .//table:database-source-query', $node);
        }
        elsif (!$sheet) {next}
        elsif ($name eq 'table:table-column') {
            my $count = $self->_repeat($sheet, $node, 'number-columns-repeated');
            my $end   = (@{$sheet->{columns}} ? $sheet->{columns}[-1][0] : 0) + $count;
            $self->fail('more than ' . $self->max_columns . ' columns in worksheet ' . $sheet->{sheet}->name)
                if $end > $self->max_columns;
            push @{$sheet->{columns}}, [$end, _attr($node, 'table', 'default-cell-style-name')];
            my $length = $state->{column_widths}{_attr($node, 'table', 'style-name') // ''};
            $sheet->{sheet}->add_widths($end - $count, $end - 1, $self->_width($length)) if defined $length;
        }
        elsif ($name eq 'table:shapes')                {_shapes($state, $sheet, $node)}
        elsif ($name eq 'calcext:conditional-formats') {$sheet->{features}{'conditional formatting'} = 1}
        elsif ($name eq 'table:table-source')          {$sheet->{features}{'external data connection'} = 1}
    }
    return;
}

# Spreadsheet width units per inch of an ODS column width: the ratio
# LibreOffice uses when it saves its default font's widths as XLSX.
my $UNITS_PER_INCH = 12.975;
my %INCHES = (in => 1, cm => 1 / 2.54, mm => 1 / 25.4, pt => 1 / 72, pc => 1 / 6);

# A length this reader cannot read gives 0, a width that import reports as
# not converted.
sub _width {
    my ($self, $length) = @_;
    my ($number, $unit) = $length =~ /\A([0-9]{1,15}(?:\.[0-9]{1,15})?)(in|cm|mm|pt|pc)\z/ or return 0;
    return $number * $INCHES{$unit} * $UNITS_PER_INCH;
}

# Cell styles and data styles of styles.xml and content.xml.
sub _styles {
    my ($self, $state, $root) = @_;
    for my $node ($XPC->findnodes('.//style:style[@style:family="table-column"]', $root)) {
        my ($width) = $XPC->findnodes('style:table-column-properties/@style:column-width', $node);
        $state->{column_widths}{_attr($node, 'style', 'name') // next} = $width->value if $width;
    }
    for my $node ($XPC->findnodes('.//style:style[@style:family="table-cell"]', $root)) {
        my %props;
        for my $child ($XPC->findnodes('style:table-cell-properties | style:text-properties | style:paragraph-properties', $node)) {
            for my $attr (grep {$_->nodeType == XML_ATTRIBUTE_NODE} $child->attributes) {
                my $prefix = $PREFIX{$attr->namespaceURI // ''} // next;
                my $key    = "$prefix:" . $attr->localName;
                $props{$key} = $attr->value if $IS_VISUAL{$key};
            }
        }
        $state->{styles}{_attr($node, 'style', 'name') // next} = {
            parent => _attr($node, 'style', 'parent-style-name'),
            data   => _attr($node, 'style', 'data-style-name'),
            map    => scalar $XPC->findnodes('style:map', $node)->size,
            props  => \%props,
        };
    }
    for my $node ($XPC->findnodes('.//number:*', $root)) {
        next unless $node->localName =~ /-style\z/;
        $state->{data}{_attr($node, 'style', 'name') // next} = $self->_code($node);
    }
    delete @$state{qw(resolved visual)};
    return;
}

# An Excel-dialect format code for a data style, for display and for the
# format facts of Convert::NumberFormat.
sub _code {
    my ($self, $style) = @_;
    my $kind = $style->localName;
    return '@' if $kind eq 'text-style';
    return undef if $kind eq 'boolean-style';
    my $duration = (_attr($style, 'number', 'truncate-on-overflow') // 'true') eq 'false';
    my $code = '';
    for my $part ($style->childNodes) {
        next unless $part->nodeType == XML_ELEMENT_NODE && ($part->namespaceURI // '') eq $NS{number};
        my $name = $part->localName;
        my $long = (_attr($part, 'number', 'style') // '') eq 'long';
        if ($name eq 'number' || $name eq 'scientific-number') {
            my $places = $self->_places($part, 'decimal-places') // 0;
            my $min    = $self->_places($part, 'min-decimal-places') // $places;
            $min = $places if $min > $places;
            $code .= (_attr($part, 'number', 'grouping') // '') eq 'true' ? '#,##0' : '0';
            $code .= '.' . ('0' x $min) . ('#' x ($places - $min)) if $places > 0;
            $code .= 'E+00' if $name eq 'scientific-number';
        }
        elsif ($name eq 'fraction')        {$code .= '# ?/?'}
        elsif ($name eq 'text')            {$code .= _literal($part->textContent)}
        elsif ($name eq 'currency-symbol') {$code .= '[$' . $part->textContent . ']'}
        elsif ($name eq 'year')            {$code .= $long ? 'yyyy' : 'yy'}
        elsif ($name eq 'month') {
            my $textual = (_attr($part, 'number', 'textual') // '') eq 'true';
            $code .= $textual ? ($long ? 'mmmm' : 'mmm') : ($long ? 'mm' : 'm');
        }
        elsif ($name eq 'day')         {$code .= $long ? 'dd' : 'd'}
        elsif ($name eq 'day-of-week') {$code .= $long ? 'dddd' : 'ddd'}
        elsif ($name eq 'hours') {
            my $hours = $long ? 'hh' : 'h';
            $code .= $duration ? "[$hours]" : $hours;
            $duration = 0;
        }
        elsif ($name eq 'minutes') {$code .= $long ? 'mm' : 'm'}
        elsif ($name eq 'seconds') {
            $code .= $long ? 'ss' : 's';
            my $places = $self->_places($part, 'decimal-places') // 0;
            $code .= '.' . ('0' x $places) if $places > 0;
        }
        elsif ($name eq 'am-pm') {$code .= 'AM/PM'}
    }
    $self->check_format($code);
    return length $code ? $code : undef;
}

sub _places {
    my ($self, $part, $name) = @_;
    my $places = _attr($part, 'number', $name) // return undef;
    $self->fail('invalid decimal places ' . $S->short($places) . ' in a number format') unless $places =~ /\A[0-9]{1,2}\z/;
    return $places;
}

sub _literal {
    my ($text) = @_;
    return $text if $text =~ m{\A[\s\-.:/,%()]*\z};
    return '"' . ($text =~ s/"//gr) . '"';
}

# The resolved properties of a cell style: data style and inherited
# formatting properties.
sub _resolve {
    my ($state, $name) = @_;
    my $resolved = $state->{resolved} //= {};
    return $resolved->{$name} if $resolved->{$name};
    # The chain up to the first resolved style, a missing one or a cycle;
    # then each style resolves through its parent's result.
    my (@chain, %seen);
    for (my $current = $name; defined $current && !$resolved->{$current} && !$seen{$current}++; ) {
        my $style = $state->{styles}{$current} // last;
        push @chain, $current;
        $current = $style->{parent};
    }
    my $parent = @chain && defined $state->{styles}{$chain[-1]}{parent} ? $resolved->{$state->{styles}{$chain[-1]}{parent}} : undef;
    for my $current (reverse @chain) {
        my $style = $state->{styles}{$current};
        my $inherited = $parent ? $parent->{props} : {};
        # A style without properties of its own shares its parent's.
        my $props = %{$style->{props}} ? {%$inherited, %{$style->{props}}} : $inherited;
        $parent = $resolved->{$current} = {
            data  => $style->{data} // ($parent && $parent->{data}),
            map   => $style->{map} || ($parent && $parent->{map}),
            props => $props,
        };
        $parent->{code} = defined $parent->{data} ? $state->{data}{$parent->{data}} : undef;
    }
    return $resolved->{$name} //= {code => undef, map => 0, props => {}};
}

sub _visual {
    my ($state, $name) = @_;
    return $state->{visual}{$name} //= do {
        my $style   = _resolve($state, $name)->{props};
        my $default = _resolve($state, 'Default')->{props};
        (grep {
            my $value = $style->{$_};
            defined $value && !$NEUTRAL{$value} && $value ne ($default->{$_} // '')
        } @VISUAL) ? 1 : 0;
    };
}

# The default cell style of a column: a binary search over the column
# definitions, [end column (exclusive), style].
sub _column_style {
    my ($sheet, $column) = @_;
    my $columns = $sheet->{columns};
    my ($low, $high) = (0, scalar @$columns);
    while ($low < $high) {
        my $middle = int(($low + $high) / 2);
        if   ($columns->[$middle][0] > $column) {$high = $middle}
        else                                    {$low  = $middle + 1}
    }
    return $low < @$columns ? $columns->[$low][1] : undef;
}

sub _row {
    my ($self, $state, $sheet, $row_node) = @_;
    my $repeat = $self->_repeat($sheet, $row_node, 'number-rows-repeated');
    my $first  = $sheet->{row};
    $sheet->{row} += $repeat;
    my ($column, $values, @cells) = (0, 0);
    for my $node ($row_node->childNodes) {
        next unless $node->nodeType == XML_ELEMENT_NODE && ($node->namespaceURI // '') eq $NS{table};
        my $local = $node->localName;
        next unless $local eq 'table-cell' || $local eq 'covered-table-cell';
        my $count = $self->_repeat($sheet, $node, 'number-columns-repeated');
        my $style = _attr($node, 'table', 'style-name') // _attr($row_node, 'table', 'default-cell-style-name')
            // _column_style($sheet, $column) // 'Default';
        if (_visual($state, $style))                              {$sheet->{features}{'visual formatting'} = 1}
        if (_resolve($state, $style)->{map})                       {$sheet->{features}{'conditional formatting'} = 1}
        if (defined _attr($node, 'table', 'content-validation-name')) {$sheet->{features}{'data validation'} = 1}
        _shapes($state, $sheet, $node);
        if ($local eq 'table-cell') {
            my %cell = $self->_cell($state, $node, $style, $first, $column);
            if (%cell) {
                if (defined(my $offset = delete $cell{offset})) {
                    $self->count_cells(1);
                    push @{$sheet->{at}}, [$first, $column, "time zone offset $offset not converted, local time kept"];
                }
                # Strings, errors, dates with any number of decimals; a
                # number is short.
                my $characters = length($cell{formula} // '') + length($cell{currency} // '');
                $characters += length $cell{value} if ($cell{kind} // 'number') !~ /\A(?:number|boolean)\z/;
                $self->count_text($characters * $count * $repeat);
                push @cells, [$column, $count, \%cell];
                $values += $count;
            }
            if ($XPC->findnodes('office:annotation', $node)->size) {
                $self->count_cells(1);
                push @{$sheet->{at}}, [$first, $column, 'comment not converted'];
            }
            my $across = $self->_repeat($sheet, $node, 'number-columns-spanned', 'span');
            my $down   = $self->_repeat($sheet, $node, 'number-rows-spanned',    'span');
            $self->fail('more than ' . $self->max_rows . ' rows in worksheet ' . $sheet->{sheet}->name)
                if $first + $down > $self->max_rows;
            $self->fail('more than ' . $self->max_columns . ' columns in worksheet ' . $sheet->{sheet}->name)
                if $column + $across > $self->max_columns;
            if ($across > 1 || $down > 1) {
                my $range = $S->address($first, $column) . ':' . $S->address($first + $down - 1, $column + $across - 1);
                $self->count_cells(1);
                push @{$sheet->{at}}, [$first, $column, "merged cells $range not converted, value kept"];
            }
        }
        $column += $count;
    }
    return unless @cells;
    my $name = $sheet->{sheet}->name;
    $self->count_cells($values * $repeat);
    $self->fail('more than ' . $self->max_rows . " rows in worksheet $name") if $first + $repeat > $self->max_rows;
    my $last = $cells[-1];
    $self->fail('more than ' . $self->max_columns . " columns in worksheet $name")
        if $last->[0] + $last->[1] > $self->max_columns;
    for my $down (0 .. $repeat - 1) {
        for my $entry (@cells) {
            my ($start, $count, $cell) = @$entry;
            for my $across (0 .. $count - 1) {
                my %copy = %$cell;
                $copy{formula} = Spreadsheet::JSSS::Convert::Formula->shift_a1($copy{formula}, $down, $across)
                    if defined $copy{formula} && ($down || $across);
                if ($copy{uncached}) {
                    push @{$sheet->{at}},
                        [$first + $down, $start + $across,
                        'formula ' . $S->short($copy{formula}) . ' without cached value, imported as null'];
                    next;
                }
                $sheet->{sheet}->set($first + $down, $start + $across, %copy);
            }
        }
    }
    return;
}

# A row with its attributes and cell elements, copied one cell at a time so
# that a row of countless empty cells fails before it is built. Leaves the
# reader on the row's end.
sub _row_node {
    my ($self, $reader, $sheet) = @_;
    my $nodes = 1 + $reader->attributeCount;
    $self->fail('more than ' . $self->max_nodes . ' XML nodes in content.xml') if $nodes > $self->max_nodes;
    my $row   = $reader->copyCurrentNode(0);
    my $depth = $reader->depth;
    return $row if $reader->isEmptyElement;
    my $elements = 0;
    my $status   = eval {$reader->read} // -1;
    while ($status > 0 && $reader->depth > $depth) {
        if ($reader->nodeType == XML_READER_TYPE_ELEMENT) {
            $self->fail('more than ' . $self->max_columns . ' cell elements in a row of worksheet ' . $sheet->{sheet}->name)
                if ++$elements > $self->max_columns;
            $row->appendChild($self->copy_element($reader, 'content.xml', \$nodes));
        }
        $status = eval {$reader->read} // -1;
    }
    $self->fail('malformed XML in content.xml') if $status < 0;
    return $row;
}

# Drawing objects anchored in a cell or on the worksheet.
sub _shapes {
    my ($state, $sheet, $node) = @_;
    for my $shape ($node->childNodes) {
        next unless $shape->nodeType == XML_ELEMENT_NODE && ($shape->namespaceURI // '') eq $NS{draw};
        if ($shape->localName ne 'frame') {
            $sheet->{features}{drawing} = 1;
            next;
        }
        my ($object) = $XPC->findnodes('draw:object | draw:object-ole | draw:plugin | draw:applet', $shape);
        if ($object) {
            (my $href = _attr($object, 'xlink', 'href') // '') =~ s{\A\./}{};
            $href =~ s{/\z}{};
            $sheet->{features}{$state->{charts}{$href} ? 'chart' : 'embedded object'} = 1;
        }
        elsif ($XPC->findnodes('draw:image', $shape)->size) {
            $sheet->{features}{image} = 1;
        }
        else {
            $sheet->{features}{drawing} = 1;
        }
    }
    return;
}

# Pivot tables belong to the worksheet of their target range.
sub _pivots {
    my ($self, $state, $node) = @_;
    for my $pivot ($XPC->findnodes('table:data-pilot-table', $node)) {
        my $target = _attr($pivot, 'table', 'target-range-address') // '';
        my ($name) = $target =~ /\A\$?('(?:[^']|'')*'|[^.]*)\./;
        $name = substr($name, 1, -1) =~ s/''/'/gr if defined $name && $name =~ /\A'/;
        my $sheet = defined $name ? $state->{by_name}{$name} : undef;
        ($sheet // $state->{sheets}[0] // next)->{features}{'pivot table'} = 1;
    }
    return;
}

sub _cell {
    my ($self, $state, $node, $style, $row, $column) = @_;
    my $type = _attr($node, 'office', 'value-type');
    my %cell;
    my $where = $S->address($row, $column);
    if ((_attr($node, 'calcext', 'value-type') // '') eq 'error') {
        %cell = (kind => 'error', value => _text($node, $self));
    }
    elsif (!defined $type) {
        # A formula without cached value, as some generators write it.
        my $formula = _attr($node, 'table', 'formula') // return;
        $self->check_formula($formula, $where);
        return (uncached => 1, formula => _formula($formula));
    }
    elsif ($type eq 'float' || $type eq 'percentage' || $type eq 'currency') {
        my $value = _attr($node, 'office', 'value') // '';
        my $number = $self->number($value) // $self->fail('invalid number ' . $S->short($value) . " in cell $where");
        my $code  = _resolve($state, $style)->{code};
        my %facts = %{$self->format_facts($code)};
        delete @facts{qw(date duration text)};
        if (defined(my $currency = _attr($node, 'office', 'currency'))) {
            delete $facts{symbol};
            $facts{currency} = $currency;
        }
        %cell = (%facts, kind => 'number', value => Spreadsheet::JSSS::JSON::format_number($number));
        $cell{code} = $code if defined $code;
    }
    elsif ($type eq 'date') {
        my $value = _attr($node, 'office', 'date-value') // '';
        my ($date, $time, $offset)
            = $value =~ /\A([0-9]{4}-[0-9]{2}-[0-9]{2})(?:T([0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?))?(?:Z|([-+][0-9]{2}:[0-9]{2}))?\z/
            or $self->fail('invalid date ' . $S->short($value) . " in cell $where");
        $self->check_date_time($value, $where, $date, $time);
        $time =~ s/\.?0+\z// if defined $time && $time =~ /\./;
        %cell = defined $time && $time ne '00:00:00' ? (kind => 'datetime', value => "${date}T$time") : (kind => 'date', value => $date);
        $cell{offset} = $offset if defined $offset;
        my $code = _resolve($state, $style)->{code};
        $cell{code} = $code if defined $code;
    }
    elsif ($type eq 'time') {
        my $value = _attr($node, 'office', 'time-value') // '';
        my ($sign, $d, $h, $m, $s) = $value =~ /\A(-?)P(?:([0-9]+)D)?(?:T(?:([0-9]+)H)?(?:([0-9]+)M)?(?:([0-9]+(?:\.[0-9]+)?)S)?)?\z/
            or $self->fail('invalid time ' . $S->short($value) . " in cell $where");
        my $seconds = (($d // 0) * 24 + ($h // 0)) * 3600 + ($m // 0) * 60 + ($s // 0);
        my $code = _resolve($state, $style)->{code};
        if ($sign || $seconds >= 86_400) {
            %cell = (kind => 'number', value => Spreadsheet::JSSS::JSON::format_number(($sign ? -1 : 1) * $seconds / 86_400));
        }
        else {
            my $whole = int $seconds;
            my $text  = sprintf '%02d:%02d:%02d', int($whole / 3600), int($whole / 60) % 60, $whole % 60;
            my ($fraction) = ($s // '') =~ /(\.[0-9]+)\z/;
            $fraction =~ s/0+\z// if defined $fraction;
            $text .= $fraction if defined $fraction && $fraction ne '.';
            %cell = (kind => 'time', value => $text);
        }
        $cell{code} = $code if defined $code;
    }
    elsif ($type eq 'boolean') {
        %cell = (kind => 'boolean', value => (_attr($node, 'office', 'boolean-value') // '') eq 'true' ? 1 : 0);
    }
    else {
        my $value = _attr($node, 'office', 'string-value');
        %cell = (kind => 'string', value => defined $value ? $value : _text($node, $self));
    }
    my $formula = _attr($node, 'table', 'formula');
    if (defined $formula) {
        $self->check_formula($formula, $where);
        $cell{formula} = _formula($formula);
    }
    return %cell;
}

# The text of a cell: paragraphs joined by line breaks, with ODF space,
# tab and line-break elements; annotations are not cell text.
sub _text {
    my ($node, $format) = @_;
    # Characters of the whole cell so far, for the space run check.
    my $built = 0;
    my $inline;
    $inline = sub {
        my ($element) = @_;
        my $text = '';
        for my $child ($element->childNodes) {
            if ($child->nodeType == XML_TEXT_NODE || $child->nodeType == XML_CDATA_SECTION_NODE) {
                $text .= $child->data;
                $built += length $child->data;
                next;
            }
            next unless $child->nodeType == XML_ELEMENT_NODE;
            my $ns = $child->namespaceURI // '';
            next if $ns eq $NS{office} || $ns eq $NS{draw};
            my $local = $child->localName;
            if ($ns eq $NS{text} && $local eq 's') {
                my $count = _attr($child, 'text', 'c') // 1;
                $count = 1 unless $count =~ /\A[0-9]+\z/;
                # A space run counts before it is expanded.
                $format->check_text($built + $count) if $format;
                $text .= ' ' x $count;
                $built += $count;
            }
            elsif ($ns eq $NS{text} && $local eq 'tab')        {$text .= "\t"; $built++}
            elsif ($ns eq $NS{text} && $local eq 'line-break') {$text .= "\n"; $built++}
            else                                                {$text .= $inline->($child)}
        }
        return $text;
    };
    my @paragraphs = map {$inline->($_)} $XPC->findnodes('text:p | text:h', $node);
    undef $inline;
    return join "\n", @paragraphs;
}

# An OpenFormula cell formula in A1 notation: [.B2] is B2, [.A1:.B3] is
# A1:B3, [$Sheet2.A1] is Sheet2!A1, and ; separates arguments.
sub _formula {
    my ($text) = @_;
    $text =~ s/\A(?:of|oooc|msoxl):(?==)//;
    $text =~ s/\A=//;
    my @parts = split /("(?:[^"]|"")*")/, $text;
    for my $part (@parts) {
        next if $part =~ /\A"/;
        $part =~ s{\[([^\]]*)\]}{
            join ':', map {
                my ($sheet, $cell) = /\A\$?('(?:[^']|'')*'|[^.']*)\.(.*)\z/ ? ($1, $2) : ('', $_);
                length $sheet ? "$sheet!$cell" : $cell;
            } split /:/, $1;
        }ge;
        $part =~ tr/;/,/;
    }
    return join '', @parts;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Format::ODS - OpenDocument spreadsheets, import only

=head1 SYNOPSIS

    jsss convert inventory.ods inventory.jsss

=head1 DESCRIPTION

The C<.ods> format, as a source only: no Perl library writes ODS.

The reader works on the package parts with
L<Spreadsheet::JSSS::Format::Role::Package> and streams F<content.xml> one
row at a time. Cell values come from their typed attributes
(C<office:value-type>, C<office:value>, C<office:date-value>,
C<office:time-value>, C<office:boolean-value>); error results are known by
LibreOffice's C<calcext:value-type="error">. A currency cell names its
currency in C<office:currency>, so its unit is never guessed from a symbol.

Number, date and time styles are turned into Excel-dialect format codes,
which become the column C<display> and give the format facts of
L<Spreadsheet::JSSS::Convert::NumberFormat>. A cell without its own style
takes the row's, then the column's default cell style.

Repeated rows and cells are expanded only if they hold values, and count
against the cell limit before expansion; a formula in a repeat is moved
like a formula filled down or across. Cell text keeps its spaces as
written, as LibreOffice reads its own files.

Comments, merged cells, drawings, charts (known from the manifest), images,
embedded objects, pivot tables, conditional formatting, data validation,
macros (C<Basic/>, C<Scripts/>), linked sheets, DDE links and database
sources are reported. A cell style that differs from the default cell
style in font, color, background, border or alignment is visual
formatting.

=head1 METHODS

=head2 read_sheets

The worksheets of the file, as L<Spreadsheet::JSSS::Format::Role::Reader> defines.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format>, F<docs/jsss/conversion.md>

=cut
