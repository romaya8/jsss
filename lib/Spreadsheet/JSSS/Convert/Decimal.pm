package Spreadsheet::JSSS::Convert::Decimal;

use strict;
use warnings;

my $MAX = '9007199254740991';

# Splits a decimal string such as -1.25e+3 into sign, digits without leading
# zeros, and the power of ten of the last digit.
sub _parts {
    my ($text) = @_;
    my ($sign, $whole, $fraction, $exponent) = $text =~ /\A(-?)([0-9]*)(?:\.([0-9]*))?(?:[eE]([-+]?[0-9]+))?\z/
        or die "not a decimal number: $text\n";
    $fraction //= '';
    my $digits = "$whole$fraction" =~ s/\A0+//r;
    my $power  = ($exponent // 0) - length $fraction;
    if ($digits eq '') {
        return ('', '0', 0);
    }
    while ($digits =~ s/0\z//) {$power++}
    return ($sign, $digits, $power);
}

sub _in_range {
    my ($digits) = @_;
    return length($digits) < 16 || length($digits) == 16 && $digits le $MAX;
}

# The integer text of $text × 10^$n, or undef if that is not an integer
# within ±(2^53−1). Exact: the decimal point is moved on the digits.
sub shift_to_integer {
    my ($class, $text, $n) = @_;
    my ($sign, $digits, $power) = _parts($text);
    return '0' if $digits eq '0';
    $power += $n;
    return undef if $power < 0;
    $digits .= '0' x $power;
    return undef unless _in_range($digits);
    return "$sign$digits";
}

# The integer text of $text × 10^$n rounded half away from zero on the
# digits, or undef outside ±(2^53−1).
sub round_to_integer {
    my ($class, $text, $n) = @_;
    my ($sign, $digits, $power) = _parts($text);
    $power += $n;
    if ($power >= 0) {
        $digits .= '0' x $power;
    }
    else {
        my $cut   = -$power;
        my $whole = $cut < length $digits ? substr($digits, 0, length($digits) - $cut) : '';
        my $first = $cut <= length $digits ? substr($digits, length($digits) - $cut, 1) : '0';
        $digits = ($whole =~ s/\A0+//r) || '0';
        $digits = _increment($digits) if $first ge '5';
    }
    return undef unless _in_range($digits);
    return $digits eq '0' ? '0' : "$sign$digits";
}

sub _increment {
    my ($digits) = @_;
    my $i = length($digits) - 1;
    while ($i >= 0 && substr($digits, $i, 1) eq '9') {
        substr($digits, $i--, 1) = '0';
    }
    return $i < 0 ? "1$digits" : substr($digits, 0, $i) . (substr($digits, $i, 1) + 1) . substr($digits, $i + 1);
}

# The number of fractional digits of the plain decimal form of $text.
sub decimals {
    my ($class, $text) = @_;
    my (undef, $digits, $power) = _parts($text);
    return $power < 0 ? -$power : 0;
}

sub is_integer {
    my ($class, $text) = @_;
    return defined $class->shift_to_integer($text, 0);
}

# Whether $text is an integer, whatever its size.
sub is_whole {
    my ($class, $text) = @_;
    my (undef, undef, $power) = _parts($text);
    return $power >= 0;
}

# The plain decimal text of the integer text $integer ÷ 10^$n.
sub divide {
    my ($class, $integer, $n) = @_;
    my ($sign, $digits) = $integer =~ /\A(-?)0*([0-9]*)\z/ or die "not an integer: $integer\n";
    return '0' if $digits eq '';
    return "$sign$digits" if $n == 0;
    $digits = ('0' x ($n + 1 - length $digits)) . $digits if length $digits <= $n;
    my $text = substr($digits, 0, -$n) . '.' . substr($digits, -$n);
    $text =~ s/\.?0+\z//;
    return "$sign$text";
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Convert::Decimal - exact decimal shifts for fixed-point conversion

=head1 SYNOPSIS

    Spreadsheet::JSSS::Convert::Decimal->shift_to_integer('19.99', 2);   # 1999
    Spreadsheet::JSSS::Convert::Decimal->divide('1999', 2);              # 19.99

=head1 DESCRIPTION

Moves the decimal point on the digits of a decimal string, never in binary
floating point, as F<docs/jsss/conversion.md> "Numbers" requires: 19.99 × 100
is 1998.9999999999998 in binary64, but C<shift_to_integer('19.99', 2)> is
C<1999>.

=head1 CLASS METHODS

=head2 shift_to_integer

The integer text of the value × 10^n, or C<undef> if it has a fraction left
or lies outside ±(2^53−1).

=head2 round_to_integer

The integer text of the value × 10^n rounded half away from zero on the
decimal digits, or C<undef> outside ±(2^53−1).

=head2 decimals

The number of fractional digits.

=head2 is_integer, is_whole

Whether the value is an integer within ±(2^53−1), and whether it is an
integer of any size.

=head2 divide

The plain decimal text of an integer text divided by 10^n.

=cut
