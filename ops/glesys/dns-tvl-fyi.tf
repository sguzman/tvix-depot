# DNS configuration for tvl.fyi

resource "glesys_dnsdomain" "tvl_fyi" {
  name = "tvl.fyi"
}

resource "glesys_dnsdomain_record" "tvl_fyi_NS1" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "NS"
  data   = "ns1.namesystem.se."
}

resource "glesys_dnsdomain_record" "tvl_fyi_NS2" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "NS"
  data   = "ns2.namesystem.se."
}

resource "glesys_dnsdomain_record" "tvl_fyi_NS3" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "NS"
  data   = "ns3.namesystem.se."
}

resource "glesys_dnsdomain_record" "tvl_fyi_apex_A" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "A"
  data   = var.bugry_ipv4
}

resource "glesys_dnsdomain_record" "tvl_fyi_apex_AAAA" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "AAAA"
  data   = var.bugry_ipv6
}

resource "glesys_dnsdomain_record" "tvl_fyi_nevsky_A" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "nevsky"
  type   = "A"
  data   = var.nevsky_ipv4
}

resource "glesys_dnsdomain_record" "tvl_fyi_nevsky_AAAA" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "nevsky"
  type   = "AAAA"
  data   = var.nevsky_ipv6
}

resource "glesys_dnsdomain_record" "tvl_fyi_bugry_A" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "bugry"
  type   = "A"
  data   = var.bugry_ipv4
}

resource "glesys_dnsdomain_record" "tvl_fyi_bugry_AAAA" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "bugry"
  type   = "AAAA"
  data   = var.bugry_ipv6
}

# Explicit records for all services running on nevsky
resource "glesys_dnsdomain_record" "tvl_fyi_nevsky_services" {
  domain   = glesys_dnsdomain.tvl_fyi.id
  type     = "CNAME"
  data     = "nevsky.tvl.fyi."
  host     = each.key
  for_each = toset(local.nevsky_services)
}

# Explicit records for all services running on bugry
resource "glesys_dnsdomain_record" "tvl_fyi_bugry_services" {
  domain   = glesys_dnsdomain.tvl_fyi.id
  type     = "CNAME"
  data     = "bugry.tvl.fyi."
  host     = each.key
  for_each = toset(local.bugry_services)
}

resource "glesys_dnsdomain_record" "tvl_fyi_net_CNAME" {
  domain = glesys_dnsdomain.tvl_fyi.id
  type   = "CNAME"
  data   = "sanduny.tvl.su."
  host   = "net"
}

# Binary cache round-robin setup (experimental; only on .fyi)

resource "glesys_dnsdomain_record" "cache_tvl_fyi_A" {
  domain   = glesys_dnsdomain.tvl_fyi.id
  host     = "cache"
  type     = "A"
  data     = each.key
  for_each = toset([var.nevsky_ipv4])
}

resource "glesys_dnsdomain_record" "cache_tvl_fyi_AAAA" {
  domain   = glesys_dnsdomain.tvl_fyi.id
  host     = "cache"
  type     = "AAAA"
  data     = each.key
  for_each = toset([var.nevsky_ipv6])
}

# Builderball cache records

resource "glesys_dnsdomain_record" "tvl_fyi_cache_nevsky_CNAME" {
  domain = glesys_dnsdomain.tvl_fyi.id
  type   = "CNAME"
  data   = "nevsky.tvl.fyi."
  host   = "nevsky.cache"
}

# timeweb.cloud mail setup
resource "glesys_dnsdomain_record" "tvl_fyi_MX1" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "MX"
  data   = "10 mx1.timeweb.ru."
}

resource "glesys_dnsdomain_record" "tvl_fyi_MX2" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "MX"
  data   = "20 mx2.timeweb.ru."
}

resource "glesys_dnsdomain_record" "tvl_fyi_SPF" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "@"
  type   = "TXT"
  data   = "v=spf1 include:_spf.timeweb.ru ~all"
}

resource "glesys_dnsdomain_record" "tvl_fyi_DKIM" {
  domain = glesys_dnsdomain.tvl_fyi.id
  host   = "dkim._domainkey"
  type   = "TXT"
  data   = "k=rsa; p=MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAuzHBmH8qy3Uw0UpDLtf+iz5UmR/ebScjBaRJOBzC4HLbSnUj8beYF0Yu6eYrDSHUpuynuUFU+MeJrzf/S+YWdDFyUQW8/wjKdyNKZnAfu0VDec2KSLeUqkuJm0bBMK8IryxAbnonvQVjtGmHeWqtDVCKH/p2YEiU5D6cVw6p93pQUVZNJJk3rebVHLSKVMSZd8R8WNW0gWP+YSXwb2zev2px478Vpi9n7kDxUKjRMhPa42BGq021mdV4D6uU2HlAfFlhs6r+jGOp//PsWMY0EqdHSlBsNiHtwLcwojsbTgn+A7RVOiCU+Bl859UwU2WJgb+fs2M1swXEDeWazd91OQIDAQAB"
}

