package Spreadsheet::JSSS::Convert::NumberFormat;

use strict;
use warnings;
use utf8;

# Built-in number formats of Excel (ECMA-376 Part 1, 18.8.30).
my %BUILTIN = (
    0  => 'General',    1  => '0',           2  => '0.00',        3  => '#,##0',
    4  => '#,##0.00',   9  => '0%',          10 => '0.00%',       11 => '0.00E+00',
    12 => '# ?/?',      13 => '# ??/??',     14 => 'mm-dd-yy',    15 => 'd-mmm-yy',
    16 => 'd-mmm',      17 => 'mmm-yy',      18 => 'h:mm AM/PM',  19 => 'h:mm:ss AM/PM',
    20 => 'h:mm',       21 => 'h:mm:ss',     22 => 'm/d/yy h:mm', 37 => '#,##0 ;(#,##0)',
    38 => '#,##0 ;[Red](#,##0)', 39 => '#,##0.00;(#,##0.00)', 40 => '#,##0.00;[Red](#,##0.00)',
    45 => 'mm:ss',      46 => '[h]:mm:ss',   47 => 'mmss.0',      48 => '##0.0E+0',
    49 => '@',
);

# ISO 4217 codes recognized as currency literals; other three-letter
# literals, such as units, stay text.
my %ISO = map {$_ => 1} qw(
    AED AUD BGN BRL CAD CHF CLP CNY COP CZK DKK EGP EUR GBP HKD HUF IDR ILS INR ISK
    JPY KRW MXN MYR NOK NZD PEN PHP PLN RON RSD RUB SAR SEK SGD THB TRY TWD UAH USD ZAR
);

sub builtin {
    my ($class, $id) = @_;
    return $BUILTIN{$id};
}

# The facts of docs/jsss/conversion.md "Numbers" for a format code: decimals,
# percent, currency (ISO code) or symbol (a currency sign without one),
# date (date, time or datetime), duration, text.
sub analyze {
    my ($class, $code) = @_;
    return {} if !defined $code || $code =~ /\AGeneral\z/i;
    my (@literals, @brackets, $plain);
    $plain = '';
    my $section = '';
    pos($code) = 0;
    # The first section applies to positive numbers.
    while (pos($code) < length $code) {
        if    ($code =~ /\G"([^"]*)"?/gc) {push @literals, $1}
        elsif ($code =~ /\G\\(.)/gcs)     {push @literals, $1}
        elsif ($code =~ /\G\[([^\]]*)\]?/gc) {push @brackets, $1}
        elsif ($code =~ /\G[_*]./gcs)     { }
        elsif ($code =~ /\G;/gc)          {last}
        elsif ($code =~ /\G(.)/gcs)       {$plain .= $1}
    }
    my %facts;
    return {text => 1} if $plain =~ /\@/ && $plain !~ /[0#?]/;
    return {duration => 1} if grep {/\A(?:h+|m+|s+)\z/i} @brackets;

    (my $clock = $plain) =~ s{AM/PM|A/P}{}gi;
    my $has_date = $clock =~ /[yd]/i;
    my $has_time = $clock =~ /[hs]/i;
    $has_date ||= !$has_time && $clock =~ /m/i;
    if ($has_date || $has_time) {
        return {date => $has_date && $has_time ? 'datetime' : $has_date ? 'date' : 'time'};
    }

    my @currency;
    for my $bracket (@brackets) {
        push @currency, $1 if $bracket =~ /\A\$([^-]*)/;
    }
    push @currency, @literals, $plain =~ /([\$€£¥])/g;
    for my $text (@currency) {
        if ($ISO{$text} || $text =~ /€/) {
            $facts{currency} = $ISO{$text} ? $text : 'EUR';
            delete $facts{symbol};
            last;
        }
        $facts{symbol} //= $1 if $text =~ /([\$£¥]|kr|Fr\.?)/;
    }

    return \%facts if $plain =~ /[eE][-+]/;
    $facts{percent} = 1 if $plain =~ /%/;
    if (my ($digits) = $plain =~ /\.([0#?]+)/) {
        $facts{decimals} = length $digits if $digits =~ /\A0+\z/;
    }
    elsif ($plain =~ /[0#?]/) {
        $facts{decimals} = 0;
    }
    return \%facts;
}

# Date and time cells hold serial day numbers: days since 1899-12-30 (with
# Excel's nonexistent 1900-02-29 as serial 60) or, in the 1904 system,
# since 1904-01-01; the fraction is the time of day. Returns the cell kind
# and ISO 8601 value for a cell with date format $date, or nothing if the
# serial is no representable date.
sub serial_to_iso {
    my ($class, $serial, $date1904, $date) = @_;
    return if $serial < 0;
    my $days = int $serial;
    my $ms   = int(($serial - $days) * 86_400_000 + 0.5);
    if ($ms >= 86_400_000) {$days++; $ms -= 86_400_000}
    my $kind = $date eq 'time' ? ($days ? 'datetime' : 'time') : $date eq 'date' && $ms ? 'datetime' : $date;
    my $iso_time = sprintf '%02d:%02d:%02d', int($ms / 3_600_000), int($ms / 60_000) % 60, int($ms / 1000) % 60;
    $iso_time .= sprintf('.%03d', $ms % 1000) =~ s/0+\z//r if $ms % 1000;
    return (time => $iso_time) if $kind eq 'time';
    my $epoch_days;
    if ($date1904) {
        $epoch_days = $days - 24107;    # 1904-01-01 is day -24107 from 1970-01-01
    }
    else {
        return if $days == 60 || $days == 0;
        $epoch_days = $days - ($days < 60 ? 25568 : 25569);
    }
    my ($y, $m, $d) = _civil($epoch_days);
    return if $y < 1 || $y > 9999;
    my $iso_date = sprintf '%04d-%02d-%02d', $y, $m, $d;
    return (date => $iso_date) if $kind eq 'date';
    return (datetime => "${iso_date}T$iso_time");
}

# Civil date from days since 1970-01-01 (H. Hinnant's algorithm).
sub _civil {
    my ($z) = @_;
    $z += 719468;
    my $era = int(($z >= 0 ? $z : $z - 146096) / 146097);
    my $doe = $z - $era * 146097;
    my $yoe = int(($doe - int($doe / 1460) + int($doe / 36524) - int($doe / 146096)) / 365);
    my $y   = $yoe + $era * 400;
    my $doy = $doe - (365 * $yoe + int($yoe / 4) - int($yoe / 100));
    my $mp  = int((5 * $doy + 2) / 153);
    my $d   = $doy - int((153 * $mp + 2) / 5) + 1;
    my $m   = $mp + ($mp < 10 ? 3 : -9);
    return ($y + ($m <= 2), $m, $d);
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS::Convert::NumberFormat - facts of an Excel number format code

=head1 SYNOPSIS

    my $facts = Spreadsheet::JSSS::Convert::NumberFormat->analyze('#,##0.00 [$€-407]');
    # {decimals => 2, currency => 'EUR'}

=head1 DESCRIPTION

Reads the number format codes of XLSX and XLS files, which share the Excel
dialect, as far as F<docs/jsss/conversion.md> needs them. Only the first
section of a code counts, the one for positive numbers. Quoted text, escaped
characters and bracketed parts such as C<[$€-407]> or C<[Red]> are not
format characters.

=head1 CLASS METHODS

=head2 analyze

    my $facts = Spreadsheet::JSSS::Convert::NumberFormat->analyze($code);

A hash reference with any of:

=over 4

=item decimals

The fixed number of decimals, if the code shows one: C<0.00> has 2,
C<0.0#> has none.

=item percent

The code is a percent format.

=item currency

An ISO 4217 code named in the code (C<[$EUR]>, C<"CHF">) or C<EUR> for the
sign C<€>.

=item symbol

Another currency sign, such as C<$>, which names no currency
unambiguously.

=item date

C<date>, C<time> or C<datetime> for date and time formats.

=item duration

An elapsed-time format such as C<[h]:mm:ss>.

=item text

The text format C<@>.

=back

=head2 serial_to_iso

    my ($kind, $value) = Spreadsheet::JSSS::Convert::NumberFormat->serial_to_iso($serial, $date1904, $date);

The cell kind (C<date>, C<time> or C<datetime>) and ISO 8601 value of a
serial day number shown with a C<date> fact of C<$date>. A date format on a
serial with a time of day gives C<datetime>, so the time is not dropped.
Returns an empty list for serials that are no date between the years 1 and
9999, and for Excel's nonexistent 1900-02-29.

=head2 builtin

    my $code = Spreadsheet::JSSS::Convert::NumberFormat->builtin($id);

The code of a built-in number format id, or C<undef>.

=head1 SEE ALSO

L<Spreadsheet::JSSS::Convert::Sheet>

=cut
