use strict;
use warnings;
use utf8;
use Test::More;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);
use File::Temp   qw(tempdir);
use XML::LibXML;
use Spreadsheet::JSSS;
use Spreadsheet::JSSS::Format::ODS;

# Format::ODS on synthetic packages; LibreOffice files are in
# t/fixtures/19_ods.

my $dir = tempdir(CLEANUP => 1);
my $n   = 0;

my $NS = join ' ',
    'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"',
    'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"',
    'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"',
    'xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"',
    'xmlns:number="urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0"',
    'xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"',
    'xmlns:draw="urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"',
    'xmlns:xlink="http://www.w3.org/1999/xlink"';

# A package whose content.xml has the given automatic styles and body.
sub ods {
    my ($body, %opt) = @_;
    my %parts = (
        'content.xml' => qq(<office:document-content $NS><office:automatic-styles>) . ($opt{styles} // '')
            . "</office:automatic-styles><office:body><office:spreadsheet>$body</office:spreadsheet></office:body></office:document-content>",
        %{$opt{parts} // {}},
    );
    my $zip = Archive::Zip->new;
    $zip->addString($parts{$_}, $_) for sort keys %parts;
    my $file = "$dir/" . ++$n . '.ods';
    $zip->writeToFileNamed($file) == AZ_OK or die "cannot write $file";
    return $file;
}

sub sheets {
    my ($file, %limits) = @_;
    return Spreadsheet::JSSS::Format::ODS->new(path => $file, %limits)->read_sheets;
}

sub failure {
    my ($code) = @_;
    return eval {$code->(); 1} ? undef : ref $@ ? $@->message : "died: $@";
}

sub table {qq(<table:table table:name="$_[0]">$_[1]</table:table>)}
sub float {qq(<table:table-cell office:value-type="float" office:value="$_[0]"$_[1]/>)}

my $repeats = ods(table('S', '<table:table-row table:number-rows-repeated="3">'
    . float(1, ' table:number-columns-repeated="2"')
    . float(2, ' table:formula="of:=[.A1]*[.$B$1]"') . '</table:table-row>'
    . '<table:table-row table:number-rows-repeated="1048573"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>'));
my $sheet = sheets($repeats)->[0];
is_deeply([map {$sheet->get($_, 2)->{formula}} 0 .. 2], ['A1*$B$1', 'A2*$B$1', 'A3*$B$1'],
    'a formula in repeated rows moves like a formula filled down');
is_deeply([$sheet->rows, $sheet->columns, scalar keys %{$sheet->cells}], [3, 3, 9],
    'repeated cells with values are expanded, empty repeats only count positions');

my $bomb = ods(table('S', '<table:table-row table:number-rows-repeated="1000000">'
    . float(1, ' table:number-columns-repeated="1000"') . '</table:table-row>'));
is(failure(sub {sheets($bomb, max_cells => 10)}), 'more than 10 cells', 'repeats count against the cell limit before expansion');
is(failure(sub {sheets($repeats, max_rows => 2)}), 'more than 2 rows in worksheet S', 'row limit');
is(failure(sub {sheets($repeats, max_columns => 2)}), 'more than 2 columns in worksheet S', 'column limit');

for my $case (['rows', '1.5'], ['columns', '-999'], ['columns', '0'])
{
    my ($what, $count) = @$case;
    my $file = ods(table('S', $what eq 'rows'
        ? qq(<table:table-row table:number-rows-repeated="$count">) . float(1, '') . '</table:table-row>'
        : '<table:table-row>' . float(1, qq( table:number-columns-repeated="$count")) . '</table:table-row>'));
    is(failure(sub {sheets($file)}), "invalid repeat count $count in worksheet S", "$what repeated $count times");
}

# Text and formulas count once per cell they stand for, before expansion.
my $text = 'more than 100 characters of text and formulas';
my $spaces = ods(table('S', '<table:table-row><table:table-cell office:value-type="string"><text:p>a<text:s text:c="1500000000"/></text:p>'
    . '</table:table-cell></table:table-row>'));
is(failure(sub {sheets($spaces, max_text => 100)}), $text, 'a space run counts before it is expanded');
# The cells of a row count as they are read: the invalid number after them
# shows that the text failed first.
my $invalid = float('1,5', '');
{
    # Space runs in several spans count together while the text is built;
    # without the stub the count of the finished cell would fail as well.
    my $spans = ods(table('S', '<table:table-row><table:table-cell office:value-type="string"><text:p>'
        . '<text:span><text:s text:c="60"/></text:span>' x 2 . '</text:p></table:table-cell></table:table-row>'));
    no warnings 'redefine';
    local *Spreadsheet::JSSS::Format::count_text = sub { };
    is(failure(sub {sheets($spans, max_text => 100)}), $text, 'space runs of a cell count together');
}
my $cells = ods(table('S', '<table:table-row>'
    . '<table:table-cell office:value-type="string"><text:p><text:s text:c="60"/></text:p></table:table-cell>' x 2
    . "$invalid</table:table-row>"));
is(failure(sub {sheets($cells, max_text => 100)}), $text, 'the cells of a row count as they are read');
my $long = ods(table('S', '<table:table-row table:number-rows-repeated="20">'
    . '<table:table-cell office:value-type="string" table:number-columns-repeated="2"><text:p>abc</text:p></table:table-cell>'
    . '</table:table-row>'));
is(failure(sub {sheets($long, max_text => 100)}), $text, 'repeated text counts per cell');
my $formulas = ods(table('S', '<table:table-row table:number-rows-repeated="30">'
    . float(1, ' table:formula="of:=[.A1]*2"') . '</table:table-row>'));
is(failure(sub {sheets($formulas, max_text => 100)}), $text, 'repeated formulas count per cell');
my $huge = ods(table('S', '<table:table-row>' . float(1, ' table:formula="of:=' . ('1+' x 4096) . '1"') . '</table:table-row>'));
is(failure(sub {sheets($huge)}), 'formula longer than 8192 characters in cell A1', 'formula length limit');

my $uncached = ods(table('S', '<table:table-row table:number-rows-repeated="2">' . float(1, '')
    . '<table:table-cell table:formula="of:=[.A1]*2"/></table:table-row>'));
my ($read) = @{sheets($uncached)};
is_deeply([map {$_->message} @{$read->losses}],
    ['formula A1*2 without cached value, imported as null', 'formula A2*2 without cached value, imported as null'],
    'formulas without cached value are reported per cell, moved like filled formulas');
is($read->get(0, 1), undef, 'and have no value');

my $wide = ods(table('S', '<table:table-row>' . '<table:table-cell/>' x 5 . '</table:table-row>'));
is(failure(sub {sheets($wide, max_columns => 4)}), 'more than 4 cell elements in a row of worksheet S', 'cell elements per row, empty or not');

{
    # Default cell styles of columns: one lookup per cell, not a scan.
    my $columns = '<table:table-column table:default-cell-style-name="plain"/>' x 16000
        . '<table:table-column table:default-cell-style-name="bg"/>';
    my $file = ods(table('S', $columns . '<table:table-row>' . float(1, '') x 16001 . '</table:table-row>'),
        styles => '<style:style style:name="bg" style:family="table-cell"><style:table-cell-properties fo:background-color="#ffff00"/></style:style>'
            . '<style:style style:name="plain" style:family="table-cell"/>');
    my $start = time;
    is_deeply([map {$_->message} @{sheets($file)->[0]->losses}], ['visual formatting not converted'], 'the style of the last column applies');
    cmp_ok(time - $start, '<', 5, 'in time linear in the columns');
    my $too_many = ods(table('S', '<table:table-column table:number-columns-repeated="3"/>' x 2));
    is(failure(sub {sheets($too_many, max_columns => 5)}), 'more than 5 columns in worksheet S', 'column definitions count against the column limit');
}

my $notes = ods(table('S', '<table:table-row>' . '<table:table-cell><office:annotation><text:p>n</text:p></office:annotation></table:table-cell>' x 3
    . '</table:table-row>'));
{
    # Each style resolves through its parent's result, in time linear in the
    # chain; a property defined far up the chain still applies.
    my $n = 20_000;
    my $styles = '<style:style style:name="s1" style:family="table-cell"><style:table-cell-properties fo:background-color="#ffff00"/></style:style>'
        . join '', map {my $p = $_ - 1; qq(<style:style style:name="s$_" style:family="table-cell" style:parent-style-name="s$p"/>)} 2 .. $n;
    # The cells use s2 to s$n, never s1 itself.
    my $rows = join '', map {'<table:table-row>' . join('', map {qq(<table:table-cell table:style-name="s$_"/>)} @$_) . '</table:table-row>'}
        [2 .. 10_001], [10_002 .. $n];
    my $file = ods(table('S', $rows . '<table:table-row>' . float(1, qq( table:style-name="s$n")) . '</table:table-row>'), styles => $styles);
    my $start = time;
    is_deeply([map {$_->message} @{sheets($file)->[0]->losses}], ['visual formatting not converted'], 'a long style chain inherits');
    cmp_ok(time - $start, '<', 10, 'in time linear in the chain');
}
{
    # Structural: the column definitions of a worksheet are dropped when the
    # next one starts, so they are bounded per worksheet, not per file.
    my $file = ods(table('S', '<table:table-column/>' x 3) . table('T', '<table:table-row>' . float(1, '') . '</table:table-row>'));
    my @kept;
    no warnings 'redefine';
    my $row = \&Spreadsheet::JSSS::Format::ODS::_row;
    local *Spreadsheet::JSSS::Format::ODS::_row = sub {push @kept, scalar @{$_[1]{sheets}[0]{columns} // []}; goto &$row};
    sheets($file);
    is_deeply(\@kept, [0], 'column definitions of an earlier worksheet are dropped');
}
{
    # Automatic styles of styles.xml and content.xml share one node budget.
    my $style = '<style:style style:name="a"/>';
    my $two = ods(table('S', ''), styles => '</office:automatic-styles><office:automatic-styles>');
    is(failure(sub {sheets($two)}), 'more than one office:automatic-styles element in content.xml',
        'a second automatic-styles element, which would resolve every style again');
    my $small = 'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"';
    my $both = ods(table('S', ''), styles => $style,
        parts => {'styles.xml' => "<office:document-styles $small><office:styles>" . $style x 2 . '</office:styles></office:document-styles>'});
    is(failure(sub {sheets($both, max_nodes => 10)}), 'more than 10 XML nodes in content.xml',
        'styles.xml and content.xml styles count together');
}
{
    # A style inherits its parent's data style and conditions; its own
    # properties override the parent's.
    my $styles = '<number:number-style style:name="n2"><number:number number:decimal-places="2" number:min-integer-digits="1"/></number:number-style>'
        . '<style:style style:name="p" style:family="table-cell" style:data-style-name="n2">'
        . '<style:table-cell-properties fo:background-color="#ffff00"/><style:map style:condition="cell-content()&gt;0" style:apply-style-name="p"/></style:style>'
        . '<style:style style:name="c" style:family="table-cell" style:parent-style-name="p"><style:table-cell-properties fo:background-color="transparent"/></style:style>'
        . '<style:style style:name="g" style:family="table-cell" style:parent-style-name="c"/>'
        . '<style:style style:name="k" style:family="table-cell" style:parent-style-name="g"/>';
    my ($sheet) = @{sheets(ods(table('S', '<table:table-row>' . float('1.5', ' table:style-name="g"')
        . float('2.5', ' table:style-name="k"') . '</table:table-row>'), styles => $styles))};
    is_deeply([map {$sheet->get(0, $_)->{code}} 0, 1], ['0.00', '0.00'],
        'the data style is inherited, also through a parent resolved before');
    is_deeply([map {$_->message} @{$sheet->losses}], ['conditional formatting not converted'],
        'conditions are inherited; an own neutral background overrides the parent');
}
{
    my $digits = ods(table('S', '<table:table-row>' . float('1' x 20_000 . 'x', '') . '</table:table-row>'));
    my $start  = time;
    is(failure(sub {sheets($digits)}), 'invalid number ' . '1' x 100 . "\x{2026} in cell A1", 'a long invalid number is shortened');
    cmp_ok(time - $start, '<', 3, 'and rejected in linear time');

    my $error = '<table:table-cell xmlns:calcext="urn:org:documentfoundation:names:experimental:calc:xmlns:calcext:1.0"'
        . ' office:value-type="string" calcext:value-type="error" table:number-columns-repeated="2"><text:p>#<text:s text:c="59"/></text:p></table:table-cell>';
    is(failure(sub {sheets(ods(table('S', "<table:table-row>$error</table:table-row>")), max_text => 100)}), $text, 'error values count as text, per cell');

    is(failure(sub {sheets(ods(table('n' x 256, '')))}), 'worksheet name longer than 255 characters', 'worksheet name limit');

    for my $number ('<number:number number:decimal-places="1000000000"/>',
        '<number:number number:decimal-places="2" number:min-decimal-places="1000000000"/>', '<number:seconds number:decimal-places="1000000000"/>')
    {
        my $file = ods(table('S', ''), styles => qq(<number:number-style style:name="n">$number</number:number-style>));
        is(failure(sub {sheets($file)}), 'invalid decimal places 1000000000 in a number format', 'decimal places are bounded');
    }

    {
        my @warnings;
        local $SIG{__WARN__} = sub {push @warnings, @_};
        sheets(ods(table('S', ''), styles => '<number:number-style style:name="n"><number:number number:decimal-places="2" number:min-decimal-places="5"/></number:number-style>'));
        is_deeply(\@warnings, [], 'more minimum than maximum decimal places: no Perl warning');
    }

    my $number = sub {'<number:number-style style:name="n"><number:number number:decimal-places="2"/><number:text>' . $_[0] . '</number:text></number:number-style>'
            . '<style:style style:name="s" style:family="table-cell" style:data-style-name="n"/>'};
    my $row = '<table:table-row>' . float(1, ' table:style-name="s"') x 5 . '</table:table-row>';
    is(failure(sub {sheets(ods(table('S', $row), styles => $number->('k' x 1024)))}), 'number format longer than 1024 characters', 'number format limit');
    my $calls   = 0;
    my $analyze = \&Spreadsheet::JSSS::Convert::NumberFormat::analyze;
    no warnings 'redefine';
    local *Spreadsheet::JSSS::Convert::NumberFormat::analyze = sub {$calls++; goto &$analyze};
    sheets(ods(table('S', $row), styles => $number->('k')));
    is($calls, 1, 'a number format is analysed once');

    my $pivots = '<table:data-pilot-tables>' . '<table:data-pilot-table table:target-range-address="S6000.A1"/>' x 9000 . '</table:data-pilot-tables>';
    my $many   = ods(join('', map {table("S$_", '')} 1 .. 6000) . $pivots);
    $start = time;
    is_deeply([map {$_->message} @{sheets($many)->[-1]->losses}], ['pivot table not converted'], 'pivot tables of many worksheets');
    cmp_ok(time - $start, '<', 2, 'are assigned in linear time');
    my $two = ods(table('S', '') . ('<table:data-pilot-tables>' . '<table:data-pilot-table/>' x 5 . '</table:data-pilot-tables>') x 2);
    is(failure(sub {sheets($two, max_nodes => 10)}), 'more than 10 XML nodes in content.xml', 'several data-pilot-tables elements count together');
}
my $tables = ods(table('S', '') . table('T', '') . table('U', ''));
is(failure(sub {sheets($tables, max_worksheets => 2)}), 'more than 2 worksheets', 'worksheet limit');
my $bigcell = ods(table('S', '<table:table-row><table:table-cell office:value-type="string"><text:p>'
    . '<text:span/>' x 8 . '</text:p></table:table-cell></table:table-row>'));
is(failure(sub {sheets($bigcell, max_nodes => 10)}), 'more than 10 XML nodes in content.xml', 'a cell is copied within the node limit');
my $bigrow = ods(table('S', '<table:table-row>' . float(1, '') x 4 . '</table:table-row>'));
is(failure(sub {sheets($bigrow, max_nodes => 10)}), 'more than 10 XML nodes in content.xml', 'a row is copied within the node limit');
is(scalar keys %{sheets($bigrow, max_nodes => 13)->[0]->cells}, 4, 'a row within the node limit');
my $bigstyles = ods(table('S', ''), styles => '<style:style style:name="a"/>' x 6);
is(failure(sub {sheets($bigstyles, max_nodes => 10)}), 'more than 10 XML nodes in content.xml',
    'automatic styles are copied within the node limit');
my $huge_repeat = ods(table('S', '<table:table-row table:number-rows-repeated="100000000000000000000">' . float(1, '') . '</table:table-row>'));
is(failure(sub {sheets($huge_repeat)}), 'more than 1000000 cells', 'a huge repeat fails the cell limit');
for my $span ('inf', '0') {
    my $file = ods(table('S', qq(<table:table-row><table:table-cell office:value-type="float" office:value="1" table:number-columns-spanned="$span"/></table:table-row>)));
    is(failure(sub {sheets($file)}), "invalid span count $span in worksheet S", "columns spanned $span");
}
my $wide_span = ods(table('S', '<table:table-row><table:table-cell office:value-type="float" office:value="1" table:number-rows-spanned="2000000"/></table:table-row>'));
is(failure(sub {sheets($wide_span)}), 'more than 1048576 rows in worksheet S', 'a span beyond the grid');
my $zone = ods(table('S', '<table:table-row><table:table-cell office:value-type="date" office:date-value="2026-12-07T10:00:00-03:00"/></table:table-row>'));
my ($zs) = @{sheets($zone)};
is($zs->get(0, 0)->{value}, '2026-12-07T10:00:00', 'an ODS date-time keeps its local time');
is_deeply([map {$_->message} @{$zs->losses}], ['time zone offset -03:00 not converted, local time kept'], 'an ODS offset is reported');
is(failure(sub {sheets($notes, max_cells => 2)}), 'more than 2 cells', 'comments on empty cells count as cells');

my $values = ods(table('S', '<table:table-row>'
    . '<table:table-cell office:value-type="time" office:time-value="PT36H00M00S"/>'
    . '<table:table-cell office:value-type="time" office:time-value="PT01H02M03.250S"/>'
    . '<table:table-cell office:value-type="date" office:date-value="2026-12-07T00:00:00"/>'
    . '<table:table-cell office:value-type="date" office:date-value="2026-12-07T08:00:00.500"/>'
    . '<table:table-cell office:value-type="string"><text:p>a<text:tab/>b<text:line-break/>c<text:span>d</text:span>'
    . '<office:annotation><text:p>note</text:p></office:annotation></text:p></table:table-cell>'
    . '</table:table-row>'));
is_deeply([map {my $c = sheets($values)->[0]->get(0, $_); "$c->{kind} $c->{value}"} 0 .. 4],
    ['number 1.5', 'time 01:02:03.25', 'date 2026-12-07', 'datetime 2026-12-07T08:00:00.5', "string a\tb\ncd"],
    'durations of a day or more are numbers; fractions kept; annotations are not cell text');

for my $case (['float', 'office:value="1,5"', 'invalid number 1,5 in cell A1'],
    ['float', 'office:value="-1e999"', 'invalid number -1e999 in cell A1'],
    ['date', 'office:date-value="7.12.2026"', 'invalid date 7.12.2026 in cell A1'],
    ['date', 'office:date-value="2026-02-29T08:00:00"', 'invalid date 2026-02-29T08:00:00 in cell A1'],
    ['time', 'office:time-value="13:40"', 'invalid time 13:40 in cell A1'])
{
    my ($type, $attr, $message) = @$case;
    my $file = ods(table('S', qq(<table:table-row><table:table-cell office:value-type="$type" $attr/></table:table-row>)));
    is(failure(sub {sheets($file)}), $message, "invalid $type value");
}

is(Spreadsheet::JSSS::Format::ODS::_formula(q{of:=SUM([.A1:.B3];[$'My Sheet'.$C$2];"a;[.b]")}),
    q{SUM(A1:B3,'My Sheet'!$C$2,"a;[.b]")}, 'OpenFormula references and separators in A1 notation');

my $styles = join '',
    '<number:date-style style:name="d"><number:day/><number:text>. </number:text><number:month number:textual="true" number:style="long"/>'
    . '<number:text> </number:text><number:year number:style="long"/></number:date-style>',
    '<number:time-style style:name="t"><number:hours/><number:text>:</number:text><number:minutes number:style="long"/>'
    . '<number:text> </number:text><number:am-pm/></number:time-style>',
    '<number:time-style style:name="e" number:truncate-on-overflow="false"><number:hours number:style="long"/><number:text>:</number:text>'
    . '<number:minutes number:style="long"/></number:time-style>',
    '<number:number-style style:name="n"><number:number number:decimal-places="3" number:min-decimal-places="1"/><number:text> kg</number:text></number:number-style>',
    '<number:currency-style style:name="c"><number:currency-symbol>CHF</number:currency-symbol><number:text> </number:text>'
    . '<number:number number:decimal-places="2" number:grouping="true"/></number:currency-style>';
my $doc = XML::LibXML->load_xml(string => qq(<office:document-styles $NS><office:styles>$styles</office:styles></office:document-styles>));
my %code = map {$_->getAttribute('style:name') => Spreadsheet::JSSS::Format::ODS->new(path => 'x.ods')->_code($_)}
    $doc->documentElement->firstChild->childNodes;
is_deeply(\%code, {d => 'd. mmmm yyyy', t => 'h:mm AM/PM', e => '[hh]:mm', n => '0.0##" kg"', c => '[$CHF] #,##0.00'},
    'data styles as Excel-dialect format codes');

my $features = ods(
    table('A', '<table:shapes><draw:rect/></table:shapes><table:table-row>'
        . '<table:table-cell table:style-name="bg" office:value-type="float" office:value="1">'
        . '<draw:frame><draw:image xlink:href="Pictures/a.png"/></draw:frame></table:table-cell>'
        . '<table:table-cell table:style-name="plain"><draw:frame><draw:object xlink:href="./Object 2"/></draw:frame></table:table-cell>'
        . '</table:table-row>')
    . table('B', '<table:table-row>' . float(1, '') . '</table:table-row>')
    . '<table:data-pilot-tables><table:data-pilot-table table:target-range-address="B.A3:B.B9"/></table:data-pilot-tables>'
    . '<table:dde-links/>',
    styles => '<style:style style:name="bg" style:family="table-cell"><style:table-cell-properties fo:background-color="#ffff00"/></style:style>'
        . '<style:style style:name="plain" style:family="table-cell"><style:table-cell-properties fo:border="none" style:rotation-align="none"/>'
        . '<style:text-properties fo:font-weight="normal"/></style:style>',
    parts => {'Basic/Standard/Module1.xml' => '<x/>'});
is_deeply([map {[map {$_->message} @{$_->losses}]} @{sheets($features)}], [
        ['drawing not converted', 'image not converted', 'embedded object not converted', 'macros not converted',
            'external data connection not converted', 'visual formatting not converted'],
        ['pivot table not converted'],
    ],
    'drawings, images, objects, file features on the first worksheet, pivot table on its target, neutral styles');

is(failure(sub {sheets(ods('', parts => {}))}), 'no worksheets', 'no worksheets');
my $zip = Archive::Zip->new;
$zip->addString('x', 'mimetype');
$zip->writeToFileNamed("$dir/empty.ods");
is(failure(sub {sheets("$dir/empty.ods")}), 'not an ODS file: no content.xml', 'not an ODS file');

# Column widths: lengths of the column styles at 12.975 units per inch.
{
    my $style = sub {qq(<style:style style:name="$_[0]" style:family="table-column"><style:table-column-properties style:column-width="$_[1]"/></style:style>)};
    my $styles = join '', $style->('in', '1in'), $style->('cm', '2.54cm'), $style->('mm', '25.4mm'), $style->('pt', '72pt'),
        $style->('pc', '6pc'), $style->('bad', '1em');
    my $columns = join '', map {qq(<table:table-column table:style-name="$_"/>)} qw(in cm mm pt pc missing);
    my ($units) = @{sheets(ods(table('S', $columns . '<table:table-column table:style-name="in" table:number-columns-repeated="2"/>'),
        styles => $styles))};
    is_deeply([map {defined ? sprintf('%.3f', $_) : undef} @{$units->widths(9)}], [('12.975') x 5, undef, '12.975', '12.975', undef],
        'units in, cm, mm, pt, pc; unknown style; repeated columns');
    # A width import cannot read is reported for its columns; the
    # conversion goes on.
    my $text = sub {qq(<table:table-cell office:value-type="string"><text:p>$_[0]</text:p></table:table-cell>)};
    my $odd  = ods(table('S', '<table:table-column table:style-name="bad"/><table:table-column table:style-name="px"/>'
        . '<table:table-row>' . $text->('A') . $text->('B') . '</table:table-row>'), styles => $styles . $style->('px', '96px'));
    is_deeply([map {$_->cell . ': ' . $_->message} @{Spreadsheet::JSSS->convert($odd, "$dir/odd_widths.jsss")}],
        ['A: column width not converted', 'B: column width not converted'], 'widths in units import cannot read');
}

done_testing;
