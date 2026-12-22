package Spreadsheet::JSSS::JSON;

use strict;
use warnings;
use B        ();
use JSON::PP ();
use Encode   ();

my $MAX_DEPTH = 64;

sub _fail {
    my ($message, $position) = @_;
    die "invalid JSON at character " . ($position + 1) . ": $message\n";
}

sub decode {
    my ($class, $text) = @_;
    pos($text) = 0;
    _space(\$text);
    my $value = _value(\$text, 0);
    _space(\$text);
    _fail('unexpected data after the value', pos($text)) if pos($text) < length $text;
    return $value;
}

sub _space {${$_[0]} =~ /\G[ \t\n\r]*/gc}

sub _value {
    my ($text, $depth) = @_;
    my $start = pos($$text);
    if ($$text =~ /\G\{/gc) {
        _fail('nesting too deep', $start) if $depth >= $MAX_DEPTH;
        my %object;
        _space($text);
        return \%object if $$text =~ /\G\}/gc;
        while (1) {
            my $name_at = pos($$text);
            _fail('expected a member name', $name_at) unless substr($$text, pos($$text), 1) eq q(");
            my $name = _string($text);
            _fail('duplicate member name ' . __PACKAGE__->encode_canonical($name), $name_at) if exists $object{$name};
            _space($text);
            _fail("expected ':'", pos($$text)) unless $$text =~ /\G:/gc;
            _space($text);
            $object{$name} = _value($text, $depth + 1);
            _space($text);
            next if $$text =~ /\G,/gc && do {_space($text); 1};
            return \%object if $$text =~ /\G\}/gc;
            _fail("expected ',' or '}'", pos($$text));
        }
    }
    if ($$text =~ /\G\[/gc) {
        _fail('nesting too deep', $start) if $depth >= $MAX_DEPTH;
        my @array;
        _space($text);
        return \@array if $$text =~ /\G\]/gc;
        while (1) {
            push @array, _value($text, $depth + 1);
            _space($text);
            next if $$text =~ /\G,/gc && do {_space($text); 1};
            return \@array if $$text =~ /\G\]/gc;
            _fail("expected ',' or ']'", pos($$text));
        }
    }
    return _string($text) if substr($$text, $start, 1) eq q(");
    if ($$text =~ /\G(-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)(?![0-9.eE+-])/gc) {
        my $number = Spreadsheet::JSSS::JSON::Number->new($1);
        my $value  = $number->value;
        _fail("number $1 is out of range", $start) if $value == 9**9**9 || $value == -9**9**9;
        return $number;
    }
    return JSON::PP::true  if $$text =~ /\Gtrue/gc;
    return JSON::PP::false if $$text =~ /\Gfalse/gc;
    return undef           if $$text =~ /\Gnull/gc;
    _fail(pos($$text) < length $$text ? 'expected a value' : 'unexpected end of text', $start);
}

my %ESCAPE = ('"' => '"', '\\' => '\\', '/' => '/', b => "\b", f => "\f", n => "\n", r => "\r", t => "\t");

sub _string {
    my ($text) = @_;
    my $start = pos($$text);
    $$text =~ /\G"/gc;
    my $string = '';
    while (1) {
        $string .= $1 if $$text =~ /\G([^"\\\x00-\x1f]+)/gc;
        last if $$text =~ /\G"/gc;
        my $at = pos($$text);
        _fail('unterminated string', $start) if $at >= length $$text;
        _fail('control character in a string', $at) unless $$text =~ /\G\\/gc;
        if ($$text =~ /\G(["\\\/bfnrt])/gc) {
            $string .= $ESCAPE{$1};
        }
        elsif ($$text =~ /\Gu([0-9A-Fa-f]{4})/gc) {
            my $code = hex $1;
            if ($code >= 0xD800 && $code <= 0xDBFF && $$text =~ /\G\\u([Dd][C-Fc-f][0-9A-Fa-f]{2})/gc) {
                $code = 0x10000 + (($code - 0xD800) << 10) + (hex($1) - 0xDC00);
            }
            $string .= chr $code;
        }
        else {
            _fail('invalid escape', $at);
        }
    }
    _fail('surrogate code point in a string', $start) if $string =~ /[\x{D800}-\x{DFFF}]/;
    _fail('noncharacter code point in a string', $start) if _has_noncharacter($string);
    return $string;
}

# Strict UTF-8 decoding. Returns (characters, undef) or (undef, message);
# well-formed UTF-8 of a surrogate or noncharacter gets its own message.
sub decode_utf8 {
    my ($class, $bytes) = @_;
    my $copy = $bytes;
    my $text = eval {Encode::decode('UTF-8', $copy, Encode::FB_CROAK)};
    return ($text, undef) if defined $text;
    $copy = $bytes;
    if (utf8::decode($copy) && $copy !~ /[^\x{0}-\x{10FFFF}]/) {
        return (undef, 'surrogate code point') if $copy =~ /[\x{D800}-\x{DFFF}]/;
        return (undef, 'noncharacter code point') if _has_noncharacter($copy);
    }
    return (undef, 'invalid UTF-8');
}

sub _has_noncharacter {
    my ($string) = @_;
    return $string =~ /[\x{FDD0}-\x{FDEF}]/ || grep {($_ & 0xFFFE) == 0xFFFE} map {ord} $string =~ /([\x{FFFE}\x{FFFF}\x{1FFFE}-\x{10FFFF}])/g;
}

sub encode_canonical {
    my ($class, $value) = @_;
    return 'null' unless defined $value;
    my $ref = ref $value;
    if ($ref eq 'ARRAY') {
        return '[' . join(',', map {$class->encode_canonical($_)} @$value) . ']';
    }
    if ($ref eq 'HASH') {
        my @names = sort {Encode::encode('UTF-16BE', $a) cmp Encode::encode('UTF-16BE', $b)} keys %$value;
        return '{' . join(',', map {_quote($_) . ':' . $class->encode_canonical($value->{$_})} @names) . '}';
    }
    return format_number($value->value) if $ref eq 'Spreadsheet::JSSS::JSON::Number';
    return $value ? 'true' : 'false' if JSON::PP::is_bool($value);
    die "cannot encode a $ref reference\n" if $ref;
    my $flags = B::svref_2object(\$value)->FLAGS;
    return format_number($value) if $flags & (B::SVp_IOK | B::SVp_NOK) && !($flags & B::SVp_POK);
    return _quote($value);
}

my %QUOTE = ('"' => '\\"', '\\' => '\\\\', "\b" => '\\b', "\f" => '\\f', "\n" => '\\n', "\r" => '\\r', "\t" => '\\t');

sub _quote {
    my ($string) = @_;
    $string =~ s/(["\\\x00-\x1f])/$QUOTE{$1} \/\/ sprintf('\\u%04x', ord $1)/ge;
    return qq("$string");
}

# ECMAScript Number::toString: the shortest digits that convert back to the
# same binary64 value, in plain notation for decimal exponents -7 < n <= 21.
sub format_number {
    my ($value) = @_;
    die "cannot encode a non-finite number\n" if $value != $value || $value == 9**9**9 || $value == -9**9**9;
    return '0' if $value == 0;
    my $sign = $value < 0 ? '-' : '';
    my $abs  = abs $value;
    my ($digits, $exponent);
    for my $precision (1 .. 17) {
        my ($mantissa, $exp) = sprintf('%.*e', $precision - 1, $abs) =~ /^([0-9.]+)e([-+][0-9]+)$/;
        (my $candidate = $mantissa) =~ tr/.//d;
        for my $delta (0, 1, -1) {
            my $try = $candidate + $delta;
            next if $try <= 0;
            my $try_exp = $exp;
            if (length($try) > $precision) {$try = substr($try, 0, $precision); $try_exp++}
            elsif (length($try) < $precision) {$try .= '9'; $try_exp--; next if length($try) != $precision}
            if ("${try}e" . ($try_exp - $precision + 1) == $abs) {
                ($digits, $exponent) = ($try, $try_exp);
                last;
            }
        }
        last if defined $digits;
    }
    $digits =~ s/0+\z//;
    my $k = length $digits;
    my $n = $exponent + 1;
    my $text;
    if ($k <= $n && $n <= 21) {
        $text = $digits . '0' x ($n - $k);
    }
    elsif (0 < $n && $n <= 21) {
        $text = substr($digits, 0, $n) . '.' . substr($digits, $n);
    }
    elsif (-6 < $n && $n <= 0) {
        $text = '0.' . '0' x (-$n) . $digits;
    }
    else {
        my $e = $n - 1;
        $text = substr($digits, 0, 1) . ($k > 1 ? '.' . substr($digits, 1) : '') . 'e' . ($e < 0 ? '-' : '+') . abs $e;
    }
    return $sign . $text;
}

package Spreadsheet::JSSS::JSON::Number;

use strict;
use warnings;

sub new {
    my ($class, $text) = @_;
    return bless \$text, $class;
}

sub text {${$_[0]}}

sub value {0 + ${$_[0]}}

sub is_integer {${$_[0]} =~ /\A(?:0|-?[1-9][0-9]*)\z/}

sub in_integer_range {
    my ($text) = ${$_[0]} =~ /\A-?0*([0-9]*)\z/ or return 0;
    return length($text) < 16 || length($text) == 16 && $text le '9007199254740991';
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::JSON - strict I-JSON reader and canonical JSON writer

=head1 SYNOPSIS

    my $row  = Spreadsheet::JSSS::JSON->decode('[1,"a",null]');
    my $text = Spreadsheet::JSSS::JSON->encode_canonical($row);

=head1 DESCRIPTION

Reads one JSON text under the rules of the specification (RFC 8259 grammar
plus the I-JSON restrictions of RFC 7493) and writes values in the JSON
Canonicalization Scheme (RFC 8785).

Numbers are decoded to L</Spreadsheet::JSSS::JSON::Number> objects that keep
their source text, because the specification checks integer form and range on
the text: C<5.0> is not an integer, and C<9007199254740993> is out of range
although binary64 reads it as 9007199254740992. General JSON libraries decode
numbers to Perl scalars and lose that text.

=head1 METHODS

=head2 decode

    my $value = Spreadsheet::JSSS::JSON->decode($characters);

Decodes a character string (already decoded from UTF-8). Arrays and objects
become array and hash references, strings Perl strings, numbers
L</Spreadsheet::JSSS::JSON::Number> objects, C<true> and C<false>
L<JSON::PP::Boolean> values, and C<null> C<undef>.

Dies with a message ending in a newline, of the form
C<invalid JSON at character N: REASON>, for a grammar error, a duplicate
member name, a surrogate or noncharacter code point in a string (literal or
escaped), a number beyond the binary64 range, or nesting deeper than 64
levels. C<N> counts characters from 1.

=head2 decode_utf8

    my ($characters, $error) = Spreadsheet::JSSS::JSON->decode_utf8($bytes);

Decodes strict UTF-8. On failure returns C<undef> and a message: C<invalid
UTF-8>, or, for well-formed UTF-8 of a code point that I-JSON forbids,
C<surrogate code point> or C<noncharacter code point>.

=head2 encode_canonical

    my $text = Spreadsheet::JSSS::JSON->encode_canonical($value);

Encodes a value in the JSON Canonicalization Scheme: no whitespace, only the
required string escapes, member names sorted by UTF-16 code units, and numbers
as L</format_number> writes them. Accepts the values that L</decode> returns
and plain Perl scalars; a scalar that Perl holds only as a number is written as
a number, any other scalar as a string.

=head1 FUNCTIONS

=head2 format_number

    my $text = Spreadsheet::JSSS::JSON::format_number($number);

Formats a finite number as ECMAScript does: the shortest digits that convert
back to the same binary64 value, with an exponent only for values from 1e21
and below 1e-6. Negative zero is written as C<0>.

=head1 Spreadsheet::JSSS::JSON::Number

A decoded JSON number.

=over 4

=item text

The number as written in the JSON text.

=item value

The number as a Perl number (binary64).

=item is_integer

True if the text is an optional C<-> followed by digits, without fraction or
exponent, except C<-0>, which the specification does not accept as an
integer.

=item in_integer_range

True if the integer text lies within +/-(2**53-1). Compared on the digits, not
on the binary64 value.

=back

=head1 SEE ALSO

L<Spreadsheet::JSSS::Worksheet>, RFC 7493, RFC 8785.

=cut
