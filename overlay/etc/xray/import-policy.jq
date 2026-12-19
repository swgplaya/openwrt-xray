def geo:
  if startswith("geosite:") then
    "ext:roscom-geosite.dat:" + ltrimstr("geosite:")
  elif startswith("geoip:") then
    "ext:roscom-geoip.dat:" + ltrimstr("geoip:")
  else .
  end;

$sub[0] as $profiles |

if ($profiles | length) != 2 or
   $profiles[0].routing != $profiles[1].routing or
   $profiles[0].dns != $profiles[1].dns
then error("Inconsistent subscription profiles")
else . end |

$profiles[0] as $profile |

if ($profile.routing.rules | type) != "array" or
   ($profile.routing.rules | length) == 0
then error("Missing routing policy")
else . end |

if ($profile.dns.servers | map(.address) | sort) !=
   ["https://77.88.8.8/dns-query","https://8.8.8.8/dns-query"]
then error("Unsupported DNS policy")
else . end |

.routing.domainStrategy = $profile.routing.domainStrategy |

.routing.rules = (
  [
    .routing.rules[] |
    select(((.inboundTag // []) |
      index("transparent")) == null)
  ] +
  [
    $profile.routing.rules[] |
    .inboundTag = ["transparent"] |

    if has("domain") then
      .domain |= map(geo)
    else . end |

    if has("ip") then
      .ip |= map(geo)
    else . end |

    if .outboundTag == "proxy" then
      del(.outboundTag) |
      .balancerTag = "failover"
    elif .outboundTag == "direct" or
         .outboundTag == "block" then .
    else error("Unsupported outbound")
    end
  ]
) |

.dns = (
  $profile.dns |
  .tag = "dns_out" |
  .disableFallbackIfMatch = true |
  .servers |= map(
    if has("domains") then
      .domains |= map(geo)
    else . end |

    if .address == "https://77.88.8.8/dns-query"
    then .skipFallback = true
    else . end
  )
)
