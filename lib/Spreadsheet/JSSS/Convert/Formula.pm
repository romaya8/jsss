package Spreadsheet::JSSS::Convert::Formula;

use Moose;
use Spreadsheet::JSSS::Convert::Sheet;

# Trees are walked recursively. Imported formulas nest at most $MAX_DEPTH
# levels, but an operator chain within $MAX_LENGTH characters, or a JSSS
# formula being exported, can be thousands of levels deep.
no warnings 'recursion';

my $MAX        = 9007199254740991;
my $MAX_LENGTH = 8192;
my $MAX_DEPTH  = 64;

# Expression tree: [name => NAME], [ref => COLUMN], [num => N, D] (the
# rational N/D), [neg => NODE], [bin => OP, LEFT, RIGHT].
has tree => (is => 'ro', isa => 'ArrayRef', required => 1);

# S of a formula read as ROUND(EXPR,0)/S, 1 for ROUND(EXPR,0); tree is EXPR.
has round_scale => (is => 'ro');

# Parses the formula of a spreadsheet cell in row $row (1-based) as far as
# the conversion subset reaches; returns undef for anything else.
sub parse_a1 {
    my ($class, $text, $row) = @_;
    return undef if length $text > $MAX_LENGTH;
    my $round_scale;
    # The shapes export writes; ROUND anywhere else is not translated.
    if ($text =~ /\A\s*ROUND\((.*),\s*0\s*\)\s*(?:\/\s*(1(?:0{1,15})))?\s*\z/s) {
        ($text, $round_scale) = ($1, $2 // 1);
    }
    my @tokens;
    pos($text) = 0;
    while (pos($text) < length $text) {
        next if $text =~ /\G\s+/gc;
        if ($text =~ /\G\$?([A-Z]{1,3})\$?([0-9]+)(?![A-Za-z0-9_.!:(\$])/gc) {
            return undef unless $2 == $row;
            my $column = 0;
            $column = $column * 26 + ord($_) - 64 for split //, $1;
            push @tokens, [ref => $column - 1];
        }
        elsif ($text =~ /\G([0-9]+)(?:\.([0-9]*))?(?![0-9A-Za-z_%.(])/gc
            || $text =~ /\G()\.([0-9]+)(?![0-9A-Za-z_%.(])/gc)
        {
            my ($whole, $fraction) = ($1, $2 // '');
            $fraction =~ s/0+\z//;
            return undef if length $fraction > 15;
            my $numerator = ($whole eq '' ? 0 : $whole) . $fraction;
            $numerator =~ s/\A0+(?=.)//;
            return undef if length $numerator > 16 || $numerator > $MAX;
            push @tokens, [num => 0 + $numerator, 10**length $fraction];
        }
        elsif ($text =~ m{\G([-+*/()])}gc) {
            push @tokens, $1;
        }
        else {
            return undef;
        }
    }
    my $tree = eval {_parse(\@tokens, 1, $MAX_DEPTH)} or return undef;
    return $class->new(tree => $tree, round_scale => $round_scale);
}

# Recursive descent over the shared grammar; $plus allows unary plus, and
# $max_depth, if given, limits nested parentheses and signs.
sub _parse {
    my ($tokens, $plus, $max_depth) = @_;
    my ($i, $depth) = (0, 0);
    my ($expression, $term, $factor);
    $expression = sub {
        my $node = $term->();
        while ($i < @$tokens && !ref $tokens->[$i] && $tokens->[$i] =~ /\A[-+]\z/) {
            my $op = $tokens->[$i++];
            $node = [bin => $op, $node, $term->()];
        }
        return $node;
    };
    $term = sub {
        my $node = $factor->();
        while ($i < @$tokens && !ref $tokens->[$i] && $tokens->[$i] =~ m{\A[*/]\z}) {
            my $op = $tokens->[$i++];
            $node = [bin => $op, $node, $factor->()];
        }
        return $node;
    };
    $factor = sub {
        die "end\n" if $i >= @$tokens;
        my $token = $tokens->[$i++];
        return $token if ref $token;
        die "deep\n" if ++$depth > ($max_depth // $depth);
        my $node;
        if    ($token eq '-')            {$node = [neg => $factor->()]}
        elsif ($token eq '+' && $plus)   {$node = $factor->()}
        elsif ($token eq '(') {
            $node = $expression->();
            die "paren\n" unless $i < @$tokens && $tokens->[$i] eq ')';
            $i++;
        }
        else {die "unexpected $token\n"}
        $depth--;
        return $node;
    };
    my $tree = $expression->();
    die "trailing\n" if $i < @$tokens;
    return $tree;
}

sub key {
    my ($self) = @_;
    my $key = _print($self->tree, sub {"C$_[0]"});
    return defined $self->round_scale ? 'ROUND(' . $key . ',0)/' . $self->round_scale : $key;
}

sub columns {
    my ($self) = @_;
    my %seen;
    my @columns;
    my $walk;
    $walk = sub {
        my ($node) = @_;
        if    ($node->[0] eq 'ref') {push @columns, $node->[1] unless $seen{$node->[1]}++}
        elsif ($node->[0] eq 'neg') {$walk->($node->[1])}
        elsif ($node->[0] eq 'bin') {$walk->($node->[2]); $walk->($node->[3])}
    };
    $walk->($self->tree);
    return sort {$a <=> $b} @columns;
}

# The JSSS column formula on stored values: references divided by their
# scale, the result multiplied by the result scale, literal factors folded.
# A formula read as ROUND(EXPR,0)/S computes stored values already when S
# is the result scale, and the JSSS result is rounded the same way; for
# another scale it returns undef.
sub to_jsss {
    my ($self, %opt) = @_;
    my $round = $self->round_scale;
    return undef if defined $round && $round != ($opt{result_scale} // 1);
    my $map;
    $map = sub {
        my ($node) = @_;
        my $type = $node->[0];
        if ($type eq 'ref') {
            my $name  = [name => $opt{names}{$node->[1]}];
            my $scale = $opt{scales}{$node->[1]} // 1;
            return $scale == 1 ? $name : [bin => '/', $name, [num => $scale, 1]];
        }
        return [neg => $map->($node->[1])] if $type eq 'neg';
        return [bin => $node->[1], $map->($node->[2]), $map->($node->[3])] if $type eq 'bin';
        return $node;
    };
    my $tree  = $map->($self->tree);
    my $scale = defined $round ? 1 : $opt{result_scale} // 1;
    $tree = [bin => '*', $tree, [num => $scale, 1]] if $scale != 1;
    return _print(_simplify($tree), sub {die "reference without name\n"});
}

sub _gcd {
    my ($a, $b) = @_;
    ($a, $b) = ($b, $a % $b) while $b;
    return $a;
}

# Folds the literal factors of a * and / chain into one trailing factor.
sub _simplify {
    my ($node) = @_;
    my $type = $node->[0];
    if ($type eq 'neg') {
        my $child = _simplify($node->[1]);
        # -(x*y) and (-x)*y are the same binary64 value; the chain form
        # needs no parentheses.
        if ($child->[0] eq 'bin' && $child->[1] =~ m{[*/]}) {
            my $left = $child;
            $left = $left->[2] while $left->[0] eq 'bin' && $left->[1] =~ m{[*/]};
            return _replace_leftmost($child, [neg => $left]);
        }
        return [neg => $child];
    }
    return $node unless $type eq 'bin';
    if ($node->[1] =~ /[-+]/) {
        return [bin => $node->[1], _simplify($node->[2]), _simplify($node->[3])];
    }
    my @items;
    my $left = $node;
    while ($left->[0] eq 'bin' && $left->[1] =~ m{[*/]}) {
        unshift @items, [$left->[1], _simplify($left->[3])];
        $left = $left->[2];
    }
    unshift @items, ['*', _simplify($left)];
    my ($numerator, $denominator) = (1, 1);
    my @factors;
    for my $item (@items) {
        my ($op, $factor) = @$item;
        if ($factor->[0] eq 'num') {
            my ($n, $d) = @$factor[1, 2];
            ($n, $d) = ($d, $n) if $op eq '/';
            return _rebuild(\@items) if $n == 0 || $numerator * $n > $MAX || $denominator * $d > $MAX;
            ($numerator, $denominator) = ($numerator * $n, $denominator * $d);
            my $gcd = _gcd($numerator, $denominator);
            ($numerator, $denominator) = ($numerator / $gcd, $denominator / $gcd);
        }
        else {
            push @factors, $item;
        }
    }
    return [num => $numerator, $denominator] unless @factors;
    return _rebuild(\@items) if $factors[0][0] eq '/';
    my $tree = $factors[0][1];
    $tree = [bin => $_->[0], $tree, $_->[1]] for @factors[1 .. $#factors];
    $tree = [bin => '*', $tree, [num => $numerator,   1]] if $numerator != 1;
    $tree = [bin => '/', $tree, [num => $denominator, 1]] if $denominator != 1;
    return $tree;
}

sub _rebuild {
    my ($items) = @_;
    my $tree = $items->[0][1];
    $tree = [bin => $_->[0], $tree, $_->[1]] for @$items[1 .. $#$items];
    return $tree;
}

sub _replace_leftmost {
    my ($node, $new) = @_;
    return $new unless $node->[0] eq 'bin' && $node->[1] =~ m{[*/]};
    return [bin => $node->[1], _replace_leftmost($node->[2], $new), $node->[3]];
}

my %PREC = ('+' => 1, '-' => 1, '*' => 2, '/' => 2);

sub _prec {
    my ($node) = @_;
    return $PREC{$node->[1]} if $node->[0] eq 'bin';
    return 3 if $node->[0] eq 'neg';
    return 4;
}

# Prints with the parentheses needed to keep the tree, operands of equal
# precedence on the right included, so evaluation order is unchanged.
sub _print {
    my ($node, $ref) = @_;
    my $type = $node->[0];
    return $node->[1] if $type eq 'name' || $type eq 'cell';
    return $ref->($node->[1]) if $type eq 'ref';
    if ($type eq 'num') {
        return $node->[2] == 1 ? $node->[1] : "($node->[1]/$node->[2])";
    }
    if ($type eq 'neg') {
        my $child = _print($node->[1], $ref);
        return '-' . (_prec($node->[1]) < 3 ? "($child)" : $child);
    }
    die "unknown node $type\n" unless $type eq q{bin};
    my $prec  = $PREC{$node->[1]};
    my $left  = _print($node->[2], $ref);
    my $right = _print($node->[3], $ref);
    $left  = "($left)"  if _prec($node->[2]) < $prec;
    $right = "($right)" if _prec($node->[3]) <= $prec;
    return "$left$node->[1]$right";
}

# The spreadsheet formula of row $row for a JSSS column formula: references
# multiplied by their scale, the result rounded and divided by the result
# scale, as in docs/jsss/conversion.md "Export".
sub to_a1 {
    my ($class, $expression, %opt) = @_;
    my @tokens;
    for my $token ($expression =~ /([a-z_][a-z0-9_]*|[0-9]+|[-+*\/()])/g) {
        push @tokens, $token =~ /\A[a-z_]/ ? [name => $token] : $token =~ /\A[0-9]/ ? [num => 0 + $token, 1] : $token;
    }
    my $tree  = _parse(\@tokens, 0);
    my $exact = ($opt{result_scale} // 1) == 1;
    my $map;
    $map = sub {
        my ($node) = @_;
        my $type = $node->[0];
        if ($type eq 'name') {
            my $name  = $node->[1];
            my $ref   = [cell => $opt{letters}{$name} . $opt{row}];
            my $scale = $opt{scales}{$name} // 1;
            $exact = 0 unless $scale == 1 && $opt{integers}{$name};
            return $scale == 1 ? $ref : [bin => '*', $ref, [num => $scale, 1]];
        }
        return [neg => $map->($node->[1])] if $type eq 'neg';
        if ($type eq 'bin') {
            $exact = 0 if $node->[1] eq '/';
            return [bin => $node->[1], $map->($node->[2]), $map->($node->[3])];
        }
        return $node;
    };
    $tree = $map->($tree);
    my $text = _print($tree, sub { });
    return $text if $exact;
    $text = "ROUND($text,0)";
    $text .= "/$opt{result_scale}" if ($opt{result_scale} // 1) != 1;
    return $text;
}

# Moves the relative references of an A1 formula by rows and columns.
sub shift_a1 {
    my ($class, $formula, $rows, $columns) = @_;
    my $S = 'Spreadsheet::JSSS::Convert::Sheet';
    my @parts = split /("[^"]*"|'[^']*')/, $formula;
    for my $part (@parts) {
        next if $part =~ /\A["']/;
        $part =~ s{(?<![A-Za-z0-9_.])(\$?)([A-Z]{1,3})(\$?)([0-9]+)(?![A-Za-z0-9_(])}{
            my $column = $1 ? $2 : $S->letter($S->column_number($2) + $columns);
            my $row    = $3 ? $4 : $4 + $rows;
            "$1$column$3$row";
        }ge;
    }
    return join '', @parts;
}

__PACKAGE__->meta->make_immutable;
1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Convert::Formula - translate between spreadsheet and JSSS formulas

=head1 SYNOPSIS

    my $formula = Spreadsheet::JSSS::Convert::Formula->parse_a1('B2*C2', 2)
        or warn 'formula outside the conversion subset';
    my $jsss = $formula->to_jsss(
        names        => {1 => 'price', 2 => 'quantity'},
        scales       => {1 => 100},
        result_scale => 100,
    );    # price*quantity

    my $a1 = Spreadsheet::JSSS::Convert::Formula->to_a1('price*quantity',
        row => 2, letters => {price => 'B', quantity => 'C'},
        scales => {price => 100}, result_scale => 100);
        # ROUND(B2*100*C2,0)/100

=head1 DESCRIPTION

Implements the formula rules of F<docs/jsss/conversion.md>. Import accepts the
subset that JSSS can express: C<+ - * />, parentheses, unary signs,
non-negative decimal literals and references to cells of the same row,
and as a whole formula the shapes that L</to_a1> writes, C<ROUND(EXPR,0)/S>
and C<ROUND(EXPR,0)>. Other functions, ranges, other rows or worksheets and
all other operators are outside it. Formulas are parsed by hand and never
evaluated with Perl.

Formulas of a column are compared by L</key>, which replaces each reference
by its column, so C<B2*C2> in row 2 and C<B3*C3> in row 3 are the same.

Translated formulas keep the evaluation order of the source. The only
rewrite is folding literal factors of a C<*>/C</> chain, such as scale
factors that cancel; the importer checks every translated formula against
the cached values, so a rounding difference cannot pass unnoticed.

=head1 METHODS

=head2 parse_a1

    my $formula = Spreadsheet::JSSS::Convert::Formula->parse_a1($text, $row);

Parses the formula text of a cell in row C<$row> (1-based), without the
leading C<=>. Returns C<undef> if the formula is outside the subset,
longer than 8192 characters, or nests parentheses and signs more than 64
levels deep.

=head2 key

A string that is equal for formulas that are equal relative to their row.

=head2 columns

The 0-based columns the formula refers to, sorted.

=head2 to_jsss

    my $text = $formula->to_jsss(names => \%names, scales => \%scales, result_scale => $scale);

The JSSS formula. C<names> and C<scales> are keyed by 0-based column.
Returns C<undef> for a formula read as C<ROUND(EXPR,0)/S> whose I<S>, 1
without C</S>, differs from C<result_scale>.

=head2 round_scale

I<S> of a formula read as C<ROUND(EXPR,0)/S>, 1 for C<ROUND(EXPR,0)>,
C<undef> otherwise.

=head2 to_a1

    my $text = Spreadsheet::JSSS::Convert::Formula->to_a1($expression, row => $row,
        letters => \%letters, scales => \%scales, result_scale => $scale, integers => \%integers);

Class method. The spreadsheet formula of a valid JSSS formula, keyed by
column name. C<ROUND> is left out only when it cannot change the result: no
division, all scales 1, and every referenced column in C<integers>.

=head2 shift_a1

    my $text = Spreadsheet::JSSS::Convert::Formula->shift_a1('A2*$B$1', 2, 1);    # B4*$B$1

Class method. Moves the relative references of a formula text by rows and
columns, as a formula filled down or across: shared formulas of XLSX and
repeated rows and cells of ODS. Absolute parts (C<$B>, C<$1>), function
names and quoted text stay.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Formula>, F<docs/jsss/conversion.md>

=cut
