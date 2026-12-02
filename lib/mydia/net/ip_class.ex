defmodule Mydia.Net.IpClass do
  @moduledoc """
  Classifies IP addresses as public or not.

  Loopback, RFC1918, link-local (including the `169.254.169.254` metadata
  address), CGNAT, ULA, benchmark, documentation, multicast and reserved
  ranges are not public. IPv4-mapped and NAT64 IPv6 forms are unwrapped and
  the embedded IPv4 address is checked.
  """

  import Bitwise

  @spec public_ip?(:inet.ip_address()) :: boolean()
  def public_ip?({a, b, _c, _d}) do
    cond do
      a == 0 -> false
      a == 10 -> false
      a == 127 -> false
      a == 169 and b == 254 -> false
      a == 172 and b in 16..31 -> false
      a == 192 and b == 168 -> false
      a == 192 and b == 0 -> false
      a == 100 and b in 64..127 -> false
      a == 198 and b in 18..19 -> false
      a >= 224 -> false
      true -> true
    end
  end

  def public_ip?({0, 0, 0, 0, 0, 0xFFFF, g7, g8}) do
    # IPv4-mapped IPv6 (::ffff:a.b.c.d) — validate the embedded IPv4.
    public_ip?(embedded_v4(g7, g8))
  end

  def public_ip?({0x0064, 0xFF9B, 0, 0, 0, 0, g7, g8}) do
    # NAT64 (64:ff9b::/96) — validate the embedded IPv4.
    public_ip?(embedded_v4(g7, g8))
  end

  def public_ip?({h1, h2, h3, h4, h5, h6, h7, h8}) do
    cond do
      {h1, h2, h3, h4, h5, h6, h7, h8} == {0, 0, 0, 0, 0, 0, 0, 0} -> false
      {h1, h2, h3, h4, h5, h6, h7, h8} == {0, 0, 0, 0, 0, 0, 0, 1} -> false
      (h1 &&& 0xFE00) == 0xFC00 -> false
      (h1 &&& 0xFFC0) == 0xFE80 -> false
      (h1 &&& 0xFF00) == 0xFF00 -> false
      h1 == 0x2001 and h2 == 0x0DB8 -> false
      true -> true
    end
  end

  defp embedded_v4(g7, g8), do: {g7 >>> 8, g7 &&& 0xFF, g8 >>> 8, g8 &&& 0xFF}
end
