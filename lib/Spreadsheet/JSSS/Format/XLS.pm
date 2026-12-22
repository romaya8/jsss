package Spreadsheet::JSSS::Format::XLS;

use Moose;
use Encode qw(encode);
use Spreadsheet::JSSS::Convert::NumberFormat;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::JSON;

extends 'Spreadsheet::JSSS::Format';
with 'Spreadsheet::JSSS::Format::Role::Reader', 'Spreadsheet::JSSS::Format::Role::Writer';

sub suffix      {'.xls'}
sub description {'Excel 97–2003 spreadsheet'}
sub max_export_formula {1024}

my $NF = 'Spreadsheet::JSSS::Convert::NumberFormat';
my $S  = 'Spreadsheet::JSSS::Convert::Sheet';

# The XLS grid.
my ($MAX_ROWS, $MAX_COLUMNS) = (65_536, 256);

# Worksheet-wide losses in report order, as in Format::XLSX.
my @FEATURES = ('chart', 'drawing', 'image', 'embedded object', 'pivot table', 'macros',
    'external data connection', 'conditional formatting', 'data validation', 'visual formatting');

# BIFF8 records that mark worksheet features (MS-XLS 2.3).
my %RECORD_FEATURE = (
    0x01B0 => 'conditional formatting',    # CondFmt
    0x0879 => 'conditional formatting',    # CondFmt12
    0x087A => 'conditional formatting',    # CF12
    0x01B2 => 'data validation',           # DVal
    0x00B0 => 'pivot table',               # SxView
);

# Object types of the Obj record (ftCmo.ot) that are no drawing loss:
# comment boxes (reported as comments) and the drop-down arrows of
# autofilters and list validations.
my %OBJ_FEATURE = (0x05 => 'chart', 0x08 => 'image', 0x19 => undef, 0x14 => undef);

# The records ParseExcel handles: BOF, BoundSheet8, the date system, Font,
# XF, Format, SST with Continue, and the cell records.
my @FONT    = (0x0031, 0x0231);
my @XF      = (0x0043, 0x0443, 0x00E0);
my @RECORDS = (0x0009, 0x0209, 0x0409, 0x0809, 0x0085, 0x0022, @FONT, @XF, 0x041E, 0x00FC, 0x003C,
    0x0006, 0x0406, 0x007E, 0x027E, 0x00BD, 0x00BE, 0x00D6, 0x00FD, 0x0201 .. 0x0205, 0x0207);

sub read_sheets {
    my ($self) = @_;
    my $path = $self->path;
    open my $fh, '<:raw', encode('UTF-8', $path) or $self->fail("cannot read: $!");
    my $size = -s $fh;
    $self->fail('XLS file larger than ' . $self->max_file_bytes . ' bytes') if $size > $self->max_file_bytes;
    my $data = do {local $/; <$fh>};
    close $fh;

    require Spreadsheet::ParseExcel;
    require OLE::Storage_Lite;
    my $ole    = OLE::Storage_Lite->new(\$data);
    my ($pps)  = $ole->getPpsSearch([map {OLE::Storage_Lite::Asc2Ucs($_)} 'Workbook', 'Book'], 1, 1);
    my $stream = $pps && \$pps->{Data};
    if ($stream) {
        # ParseExcel keeps an object per worksheet and makes one of every
        # BoundSheet8 record in the stream: count them first.
        my $count = 0;
        for (my $pos = 0; $pos + 4 <= length $$stream; $pos += 4 + unpack 'v', substr($$stream, $pos + 2, 2)) {
            $count++ if unpack('v', substr($$stream, $pos, 2)) == 0x0085;
        }
        $self->check_worksheets($count);
    }
    # Cells are converted and counted as ParseExcel reads them; it would
    # otherwise keep an object of about 0.7 KiB per cell until the end.
    my %read;    # sheet index => [[row, column, \%value, formula?], ...]
    my %visual;
    my $parser = Spreadsheet::ParseExcel->new(
        NotSetCell  => 1,
        CellHandler => sub {
            my ($book, $index, $row, $column, $cell) = @_;
            $visual{$index} = 1 if _visual($book, $cell->get_format);
            my %value = $self->_cell($book, $cell, $S->address($row, $column)) or return;
            my $name = $book->worksheet($index)->get_name;
            $self->count_cells(1);
            $self->fail('more than ' . $self->max_rows . " rows in worksheet $name") if $row >= $self->max_rows;
            $self->fail('more than ' . $self->max_columns . " columns in worksheet $name")
                if $column >= $self->max_columns;
            push @{$read{$index}}, [$row, $column, \%value, $cell->{_Kind} =~ /\AFormula/];
        },
    );
    $self->_handlers($parser, \%visual);
    my $book   = $parser->parse(\$data, _formatter()) or $self->fail('not an XLS file: ' . $parser->error);
    $self->fail('not an XLS file: no workbook stream') unless $stream;
    my %global = _globals($stream);
    $global{macros} = 1 if $ole->getPpsSearch([OLE::Storage_Lite::Asc2Ucs('_VBA_PROJECT_CUR')], 1, 1);

    my @sheets;
    my @sources = $book->worksheets;
    my %starts;
    $starts{$_->{_Pos}}++ for grep {defined $_->{_Pos}} @sources;
    my $scans = $self->_scan_sheets($stream, \%starts);
    for my $index (0 .. $#sources) {
        my $source   = $sources[$index];
        $self->check_name($source->get_name);
        my $sheet    = $S->new(name => $source->get_name, file => $path);
        my %features = map {$_ => 1} @sheets ? () : keys %global;
        my %scan     = %{(defined $source->{_Pos} && $scans->{$source->{_Pos}})
            || {features => {}, comments => [], merged => [], formulas => {}, shared => {}, widths => []}};
        $sheet->add_widths(@$_) for @{$scan{widths}};
        $sheet->default_width($scan{standard_width}) if defined $scan{standard_width};
        $features{$_} = 1 for keys %{$scan{features}};
        $features{'visual formatting'} = 1 if $visual{$index};
        my (%formulas, @at, %decoded);
        for my $entry (@{$read{$index} // []}) {
            my ($row, $column, $value, $formula) = @$entry;
            if ($formula) {
                my $tokens = $scan{formulas}{"$row,$column"};
                my $text   = defined $tokens ? _formula($tokens, $row, $column, $scan{shared}, \%decoded) : undef;
                if (defined $text) {
                    my $where = $S->address($row, $column);
                    $self->check_formula($text, $where);
                    $self->count_text(length $text);
                    $value = {%$value, formula => $text};
                }
                else {
                    $formulas{$column} = 1;
                }
            }
            $sheet->set($row, $column, %$value);
        }
        for my $area (@{$scan{merged}}) {
            my ($top, $bottom, $left, $right) = @$area;
            $self->fail('invalid merged range in worksheet ' . $sheet->name)
                if !defined $right || $top > $bottom || $left > $right || $right >= $MAX_COLUMNS;
            my $range = $S->address($top, $left) . ':' . $S->address($bottom, $right);
            push @at, [$top, $left, "merged cells $range not converted, value kept"];
        }
        push @at, map {[@$_, 'comment not converted']} @{$scan{comments}};
        $sheet->loss("$_ not converted") for grep {$features{$_}} @FEATURES;
        $sheet->loss('formulas not available in XLS, values kept', $S->letter($_))
            for sort {$a <=> $b} keys %formulas;
        $sheet->loss($_->[2], $S->address($_->[0], $_->[1]))
            for sort {$a->[0] <=> $b->[0] || $a->[1] <=> $b->[1]} @at;
        push @sheets, $sheet;
    }
    $self->fail('no worksheets') unless @sheets;
    return \@sheets;
}

# Leaves ParseExcel only the records the reader needs, because many of its
# handlers expand a range or a count of the file, and bounds what they keep.
sub _handlers {
    my ($self, $parser, $visual) = @_;
    my %original = %{$parser->{FuncTbl}};
    $parser->SetEventHandlers({map {$_ => $original{$_}} @RECORDS});

    # ParseExcel reports a formula with an empty text result at the next
    # record it handles; Window2 follows the cells of every worksheet.
    $parser->SetEventHandler(0x023E, sub { });

    # Blank cells matter only for their formatting.
    my %visual_format;
    $parser->SetEventHandler(0x00BE, sub {    # MulBlank
        my ($book, undef, undef, $data) = @_;
        my $index = $book->{_CurSheet} // return;
        return if $visual->{$index};
        my (undef, undef, @formats) = unpack 'v*', $data;
        pop @formats;                         # the last column
        $visual->{$index} = 1 if grep {$visual_format{$_} //= _visual($book, $book->{Format}[$_])} @formats;
    });

    $parser->SetEventHandler(0x00BD, sub {    # MulRk
        my ($book, undef, undef, $data) = @_;
        return unless defined $book->{_CurSheet};
        my $first = unpack 'x2v', $data . "\0" x 4;
        my $last  = unpack 'v', substr("\0\0$data", -2);
        $self->fail('malformed MulRk record in worksheet ' . $book->worksheet($book->{_CurSheet})->get_name)
            if length $data != 6 + 6 * ($last - $first + 1);
        $original{0x00BD}->(@_);
    });

    for my $type (0x00FC, 0x003C) {           # SST and Continue
        $parser->SetEventHandler($type, sub {
            my ($book) = @_;
            $original{$type}->(@_);
            my $strings = $book->{PkgStr} // [];
            $self->fail('more than ' . $self->max_cells . ' shared strings') if @$strings > $self->max_cells;
            # ParseExcel would expand the formatting runs for every cell.
            for (my $i = $#$strings; $i >= 0 && exists $strings->[$i]{Rich}; $i--) {
                delete @{$strings->[$i]}{qw(Rich Ext)};
            }
        });
    }

    for my $type (@FONT, @XF) {
        $parser->SetEventHandler($type, sub {
            my ($book) = @_;
            $original{$type}->(@_);
            $self->fail('more than ' . $self->max_styles . ' fonts or cell formats')
                if grep {@{$book->{$_} // []} > $self->max_styles} qw(Font Format);
        });
    }

    $parser->SetEventHandler(0x041E, sub {    # Format
        my ($book, undef, undef, $data) = @_;
        $original{0x041E}->(@_);
        $self->check_format($book->{FormatStr}{unpack 'v', $data} // '');
    });
    return;
}

# The reader uses raw values. ParseExcel would also format each one, in
# time cubic in the length of the number format, and would leave surrogate
# pairs in names and number formats.
sub _formatter {
    require Spreadsheet::ParseExcel::FmtDefault;
    @Spreadsheet::JSSS::Format::XLS::Raw::ISA = 'Spreadsheet::ParseExcel::FmtDefault';
    return bless {}, 'Spreadsheet::JSSS::Format::XLS::Raw';
}

sub Spreadsheet::JSSS::Format::XLS::Raw::ValFmt {''}

sub Spreadsheet::JSSS::Format::XLS::Raw::TextFmt {
    my (undef, $text, $code) = @_;
    return ($code // '') eq 'ucs2' ? _utf16($text) : $text;
}

# Decodes UTF-16BE. A surrogate without its pair stays, for the import to
# report; Encode would replace it.
sub _utf16 {
    my ($bytes) = @_;
    my $text = pack 'U*', unpack 'n*', $bytes;
    $text =~ s/([\x{D800}-\x{DBFF}])([\x{DC00}-\x{DFFF}])/chr(0x10000 + ((ord($1) - 0xD800) << 10) + ord($2) - 0xDC00)/ge;
    return $text;
}

sub _cell {
    my ($self, $book, $cell, $where) = @_;
    my $kind = $cell->{_Kind} // '';
    return if $kind =~ /Blank\z/i;
    my $value = $cell->unformatted;
    if ($kind eq 'BoolError' || $kind eq 'Formula Bool') {
        return (kind => 'boolean', value => $value eq 'TRUE' ? 1 : 0) if $value =~ /\A(?:TRUE|FALSE)\z/;
        return (kind => 'error', value => $value eq '#N/A!' ? '#N/A' : $value);
    }
    my $format = $cell->get_format;
    my $id     = $format ? $format->{FmtIdx} // 0 : 0;
    my $code   = $book->{FormatStr}{$id} // $NF->builtin($id) // 'General';
    my %code   = $code eq 'General' ? () : (code => $code);
    if ($cell->type eq 'Text') {
        my $text = _text($cell);
        $self->count_text(length $text);
        return (kind => 'string', value => $text, %code);
    }
    $self->fail("invalid number $value in cell $where") unless $self->is_finite($value);
    my $facts = $self->format_facts($code);
    my @date  = $facts->{date} ? $NF->serial_to_iso($value, $book->{Flg1904}, $facts->{date}) : ();
    return (kind => $date[0], value => $date[1], %code) if @date;
    my %number = (%$facts, kind => 'number', value => Spreadsheet::JSSS::JSON::format_number(0 + $value), %code);
    delete @number{qw(date duration text)};
    return %number;
}

# The text of a string cell: ParseExcel leaves UTF-16BE strings encoded.
sub _text {
    my ($cell) = @_;
    my $text = $cell->unformatted // q{};
    return ($cell->{Code} // q{}) eq q{ucs2} ? _utf16($text) : $text;
}

# A cell style with font, fill, border or alignment other than the default.
sub _visual {
    my ($book, $format) = @_;
    return 0 unless $format;
    my ($font, $default) = ($format->{Font}, $book->{Font}[0]);
    if ($font && $default) {
        for my $key (qw(Name Height Bold Italic Underline UnderlineStyle Strikeout Super Color)) {
            return 1 if ($font->{$key} // '') ne ($default->{$key} // '');
        }
    }
    return 1 if ($format->{Fill}[0] // 0) || grep {$_} @{$format->{BdrStyle} // []};
    return 1 if ($format->{AlignH} // 0) || ($format->{AlignV} // 2) != 2;
    return 1 if grep {$format->{$_}} qw(Wrap Rotate Indent Shrink);
    return 0;
}

# Formula tokens (MS-XLS 2.5.198) of the cell in $row and $column, 0-based,
# as A1 text without "=", for the subset that import can translate:
# references, numbers, + - * /, signs, parentheses and ROUND. $shared maps
# "row,column" of the first cell of each shared formula of the worksheet to
# [first row, last row, first column, last column, tokens]; $decoded, one
# hash per worksheet, keeps each shared formula decoded once, so a cell
# costs only its own text. Returns undef for anything else.
my %BINARY = (0x03 => '+', 0x04 => '-', 0x05 => '*', 0x06 => '/');
my %LEVEL  = ('+' => 1, '-' => 1, '*' => 2, '/' => 2);
my $ROUND  = 27;    # Ftab index of ROUND

sub _formula {
    my ($tokens, $row, $column, $shared, $decoded) = @_;
    my $base = [$row, $column];
    if (length $tokens == 5 && unpack('C', $tokens) == 0x01) {    # ptgExp
        my ($first_row, $first_column) = unpack 'x1vv', $tokens;
        my $key  = "$first_row,$first_column";
        my $area = ($shared // {})->{$key};
        return undef unless $area && $row >= $area->[0] && $row <= $area->[1] && $column >= $area->[2] && $column <= $area->[3];
        $decoded //= {};
        $decoded->{$key} //= [_template($area->[4], 1) // ()];
        my ($template) = @{$decoded->{$key}};
        return defined $template ? _render($template, $base) : undef;
    }
    my $template = _template($tokens, 0);
    return defined $template ? _render($template, $base) : undef;
}

# The tokens as a template: nested array references of text pieces, with
# a hash reference {row, field} for each ptgRefN reference, which depends on
# the cell; undef if they are not in the subset. Building it takes time
# linear in the tokens. $relative is true for shared formulas.
sub _template {
    my ($tokens, $relative) = @_;
    my @stack;    # [template, level]: 1 for + -, 2 for * /, 3 for a factor
    my $pos = 0;
    my $take = sub {
        my ($bytes) = @_;
        die "truncated\n" if $pos + $bytes > length $tokens;
        my $data = substr $tokens, $pos, $bytes;
        $pos += $bytes;
        return $data;
    };
    my $ok = eval {
        while ($pos < length $tokens) {
            my $ptg = unpack 'C', $take->(1);
            # Operand tokens (0x20 and up) with class bits 5 and 6 cleared;
            # 0 for the operator and control tokens below.
            my $base_ptg = $ptg >= 0x20 ? $ptg & 0x9F : 0;
            if (my $op = $BINARY{$ptg}) {
                die "operand\n" if @stack < 2;
                my ($right, $left) = (pop @stack, pop @stack);
                my $level = $LEVEL{$op};
                my $l = $left->[1] < $level ? ['(', $left->[0], ')'] : $left->[0];
                my $r = $right->[1] < $level || ($right->[1] == $level && $op =~ m{[-/]}) ? ['(', $right->[0], ')'] : $right->[0];
                push @stack, [[$l, $op, $r], $level];
            }
            elsif ($ptg == 0x12 || $ptg == 0x13) {    # ptgUplus, ptgUminus
                die "operand\n" unless @stack;
                my $operand = pop @stack;
                my $inner = $operand->[1] < 3 ? ['(', $operand->[0], ')'] : $operand->[0];
                push @stack, [[($ptg == 0x12 ? '+' : '-'), $inner], 3];
            }
            elsif ($ptg == 0x15) {    # ptgParen
                die "operand\n" unless @stack;
                $stack[-1] = [['(', $stack[-1][0], ')'], 3];
            }
            elsif ($ptg == 0x19) {    # ptgAttr: only spaces
                my ($flags) = unpack 'C', $take->(3);
                die "attribute\n" unless $flags == 0x40;
            }
            elsif ($ptg == 0x1E) {    # ptgInt
                push @stack, [unpack('v', $take->(2)), 3];
            }
            elsif ($ptg == 0x1F) {    # ptgNum
                my $text = Spreadsheet::JSSS::JSON::format_number(unpack 'd<', $take->(8));
                die "number\n" unless $text =~ /\A[0-9]+(?:\.[0-9]+)?\z/;
                push @stack, [$text, 3];
            }
            elsif ($base_ptg == 0x04 || $base_ptg == 0x0C) {    # ptgRef, ptgRefN
                my ($ref_row, $field) = unpack 'vv', $take->(2 + 2);
                if ($base_ptg == 0x0C) {
                    die "reference\n" unless $relative;
                    push @stack, [{row => $ref_row, field => $field}, 3];
                }
                else {
                    push @stack, [_reference($ref_row, $field), 3];
                }
            }
            elsif ($base_ptg == 0x01) {    # ptgFunc
                die "function\n" unless unpack('v', $take->(2)) == $ROUND && @stack >= 2;
                my ($digits, $value) = (pop @stack, pop @stack);
                push @stack, [['ROUND(', $value->[0], ',', $digits->[0], ')'], 3];
            }
            elsif ($base_ptg == 0x02) {    # ptgFuncVar
                my ($count, $function) = unpack 'Cv', $take->(3);
                die "function\n" unless $count == 2 && $function == $ROUND && @stack >= 2;
                my ($digits, $value) = (pop @stack, pop @stack);
                push @stack, [['ROUND(', $value->[0], ',', $digits->[0], ')'], 3];
            }
            else {
                die "token\n";
            }
        }
        1;
    };
    return undef unless $ok && @stack == 1;
    return $stack[0][0];
}

# The text of a template for the cell at $base, [row, column]; walks the
# pieces without recursion, so nesting depth costs no stack.
sub _render {
    my ($template, $base) = @_;
    my @todo = ($template);
    my $text = '';
    while (@todo) {
        my $piece = shift @todo;
        if    (ref $piece eq 'ARRAY') {unshift @todo, @$piece}
        elsif (ref $piece)            {$text .= _reference(@$piece{qw(row field)}, $base)}
        else                          {$text .= $piece}
    }
    return $text;
}

# A1 text of a ptgRef reference, or of a ptgRefN reference relative to the
# cell at $base: row and column offsets in 16 and 8 bits, sign included.
sub _reference {
    my ($ref_row, $field, $base) = @_;
    my ($ref_column, $column_relative, $row_relative) = ($field & 0x3FFF, $field & 0x4000, $field & 0x8000);
    if ($base) {
        $ref_row    = ($base->[0] + ($ref_row ^ 0x8000) - 0x8000) & 0xFFFF if $row_relative;
        $ref_column = ($base->[1] + (($ref_column & 0xFF) ^ 0x80) - 0x80) & 0xFF if $column_relative;
    }
    return ($column_relative ? '' : '$') . $S->letter($ref_column) . ($row_relative ? '' : '$') . ($ref_row + 1);
}

# Records of the substream starting at $pos: calls $code with record type,
# data and nesting depth (1 for the substream itself), until its EOF.
sub _records {
    my ($stream, $pos, $code) = @_;
    my $depth = 0;
    while ($pos + 4 <= length $$stream) {
        my ($type, $length) = unpack 'vv', substr($$stream, $pos, 4);
        my $data = substr($$stream, $pos + 4, $length);
        $pos += 4 + $length;
        $depth++ if $type == 0x0809;
        $code->($type, $data, $depth);
        $depth-- if $type == 0x000A;
        last if $depth <= 0;
    }
    return;
}

# Features of the whole file in the globals substream: chart sheets, macro
# sheets and external links. VBA macros are a storage of the OLE container.
sub _globals {
    my ($stream) = @_;
    my %features;
    _records($stream, 0, sub {
        my ($type, $data) = @_;
        if ($type == 0x0085 && length $data >= 6) {    # BoundSheet8: chart sheets and macro sheets
            my $kind = unpack('C', substr($data, 5, 1)) & 0x0F;
            $features{chart}  = 1 if $kind == 2;
            $features{macros} = 1 if $kind == 1 || $kind == 6;
        }
        elsif ($type == 0x01AE && length $data >= 4) {    # SupBook: not this file, not an add-in
            my $cch = unpack 'v', substr($data, 2, 2);
            $features{'external data connection'} = 1 unless $cch == 0x0401 || $cch == 0x3A01;
        }
        elsif ($type == 0x0876) {                          # DConn
            $features{'external data connection'} = 1;
        }
    });
    return %features;
}

# Features, comment cells and merged ranges of the worksheet substreams, by start
# position, in one pass over the stream: a substream runs from a start to
# its EOF, or to the next start. $starts counts the worksheets of each
# start; a Note or merged range counts as a cell for each of them as it is
# read. ParseExcel skips what follows an embedded chart.
sub _scan_sheets {
    my ($self, $stream, $starts) = @_;
    my (%scans, $scan, $depth);
    for (my $pos = 0; $pos + 4 <= length $$stream; ) {
        my ($type, $length) = unpack 'vv', substr($$stream, $pos, 4);
        if ($starts->{$pos}) {
            $scan  = $scans{$pos} = {features => {}, comments => [], merged => [], sheets => $starts->{$pos},
                formulas => {}, shared => {}, widths => []};
            $depth = 0;
        }
        if ($scan) {
            my $data = substr($$stream, $pos + 4, $length);
            $depth++ if $type == 0x0809;
            if ($depth > 1) {
                $scan->{features}{chart} = 1 if $type == 0x0809;    # embedded chart substream
            }
            elsif ($type == 0x0006 && length $data >= 22) {    # Formula
                my ($row, $column) = unpack 'vv', $data;
                my $size = unpack 'v', substr($data, 20, 2);
                $scan->{formulas}{"$row,$column"} = substr($data, 22, $size) if length $data >= 22 + $size;
            }
            elsif ($type == 0x04BC && length $data >= 10) {    # ShrFmla
                my ($first, $last, $left, $right) = unpack 'vvCC', $data;
                my $size = unpack 'v', substr($data, 8, 2);
                # A shared formula counts as a cell, which bounds their number.
                $self->count_cells($scan->{sheets});
                $scan->{shared}{"$first,$left"} = [$first, $last, $left, $right, substr($data, 10, $size)]
                    if length $data >= 10 + $size;
            }
            elsif ($type == 0x007D && length $data >= 6) {    # ColInfo
                my ($first, $last, $width) = unpack 'vvv', $data;
                # A width record counts as a cell, which bounds their number.
                $self->count_cells($scan->{sheets});
                push @{$scan->{widths}}, [$first, ($last < $MAX_COLUMNS ? $last : $MAX_COLUMNS - 1), $width / 256]
                    if $first <= $last && $first < $MAX_COLUMNS;
            }
            elsif ($type == 0x0099 && length $data >= 2) {    # StandardWidth
                $scan->{standard_width} = unpack('v', $data) / 256;
            }
            elsif ($type == 0x001C && length $data >= 4) {
                $self->count_cells($scan->{sheets});
                push @{$scan->{comments}}, [unpack 'vv', $data];
            }
            elsif ($type == 0x00E5) {
                my ($count, @ends) = unpack 'v*', $data;
                $count //= 0;
                $self->count_cells($count * $scan->{sheets});
                for (1 .. $count) {
                    push @{$scan->{merged}}, [splice @ends, 0, 4];
                    last if @{$scan->{merged}[-1]} < 4;    # reported as invalid
                }
            }
            elsif ($type == 0x005D && length $data >= 6) {
                my ($ft, $cb, $ot) = unpack 'vvv', $data;
                if ($ft == 0x15) {
                    my $feature = exists $OBJ_FEATURE{$ot} ? $OBJ_FEATURE{$ot} : 'drawing';
                    $scan->{features}{$feature} = 1 if defined $feature;
                }
            }
            elsif (my $feature = $RECORD_FEATURE{$type}) {
                $scan->{features}{$feature} = 1;
            }
            $depth-- if $type == 0x000A;
            undef $scan if $depth <= 0;
        }
        $pos += 4 + $length;
    }
    return \%scans;
}

sub write_sheets {
    my ($self, $sheets, $file) = @_;
    require Spreadsheet::WriteExcel;
    for my $sheet (@$sheets) {
        $self->fail("more than $MAX_ROWS rows in worksheet " . $sheet->name . ', the XLS limit')
            if $sheet->rows > $MAX_ROWS;
        $self->fail("more than $MAX_COLUMNS columns in worksheet " . $sheet->name . ', the XLS limit')
            if $sheet->columns > $MAX_COLUMNS;
    }
    my $book = Spreadsheet::WriteExcel->new(encode('UTF-8', $file)) or die "cannot write $file\n";
    my %formats;
    for my $sheet (@$sheets) {
        my $out = eval {$book->add_worksheet($sheet->name)}
            or $self->fail('worksheet name ' . $sheet->name . ' is not allowed in XLS');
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
                my $cached = $kind eq 'boolean' ? ($value ? 'TRUE' : 'FALSE') : $value;
                $status = $out->write_formula($row, $column, "=$cell->{formula}", $format, $cached);
            }
            elsif ($kind eq 'string') {
                $status = $out->write_string($row, $column, $value, $format);
            }
            elsif ($kind eq 'number') {
                $status = $out->write_number($row, $column, $value, $format);
            }
            elsif ($kind eq 'boolean') {
                # Spreadsheet::WriteExcel has no boolean cell; this is its BoolErr record.
                $out->_append(pack('vv', 0x0205, 8),
                    pack('vvvCC', $row, $column, $out->_XF($row, $column, $format), $value ? 1 : 0, 0));
                $status = 0;
            }
            else {
                # Spreadsheet dates start at 1900-01-01; the writer would
                # store an earlier one as text.
                $self->fail("date $value outside the XLS date range in cell " . $S->address($row, $column)
                        . ' of worksheet ' . $sheet->name)
                    if $kind ne 'time' && ($value !~ /\A[0-9]{4}-/ || $value lt '1900-01-01');
                my $iso = $kind eq 'date' ? "${value}T" : $kind eq 'time' ? "T$value" : $value;
                $status = $out->write_date_time($row, $column, $iso, $format);
            }
            $self->fail('text longer than XLS allows in cell ' . $S->address($row, $column) . ' of worksheet ' . $sheet->name)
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

Spreadsheet::JSSS::Format::XLS - Excel 97–2003 spreadsheets

=head1 SYNOPSIS

    jsss convert inventory.xls inventory.jsss
    jsss convert inventory.jsss inventory.xls

=head1 DESCRIPTION

The C<.xls> format (BIFF8).

Import reads cells with L<Spreadsheet::ParseExcel>, which exposes cached
formula results but not formula text. The reader decodes the token arrays
of the Formula and ShrFmla records itself, for the subset that import can
translate; a column with other formula cells keeps their values and is
reported once. Column widths come from the ColInfo and StandardWidth
records. Number formats, the 1904 date system, boolean
and error cells are read as for XLSX. ParseExcel does not report comments,
drawings, conditional formatting or data validation, so the reader also
walks the BIFF records of the workbook stream for them. The file is read
whole and must not exceed the C<max_file_bytes> limit.

Export writes with L<Spreadsheet::WriteExcel>, which lacks a boolean cell;
booleans are written as raw C<BoolErr> records. A worksheet beyond 65 536
rows or 256 columns, a worksheet name XLS does not allow, and text longer
than a cell holds are errors; nothing is truncated.

=head1 METHODS

=head2 read_sheets

The worksheets of the file, as L<Spreadsheet::JSSS::Format::Role::Reader> defines.

=head2 write_sheets

Writes the worksheets to an XLS file, as L<Spreadsheet::JSSS::Format::Role::Writer> defines.

=head2 max_export_formula

1024, the longest formula the XLS format holds.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Format>, L<Spreadsheet::JSSS::Format::XLSX>,
F<docs/jsss/conversion.md>

=cut
