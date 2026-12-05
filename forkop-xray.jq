# Xray JSON -> individual Forkop-supported share links.
# Intentionally rejects unsupported/malformed supported profiles instead of
# silently losing server credentials or transport settings.
def encoded: tostring | @uri;
def clean_name: split("\n") | join(" ") | split("\r") | join(" ") | split("\t") | join(" ");
def section($name):
  if ($name | contains("🇦🇱")) then "Youtube"
  elif ($name | contains("🇳🇱")) then "AI"
  elif ($name | endswith("Germany #2") or endswith("Germany # 2") or
        endswith("Germany #5") or endswith("Germany # 5") or
        endswith("Poland #1") or endswith("Poland # 1") or
        endswith("Poland #2") or endswith("Poland # 2") or
        contains("Finland") or contains("Sweden") or contains("Vena")) then "Gemini"
  elif ($name | endswith("AUTO-EU")) then "Other"
  else "" end;
def hostport($address; $port):
  if (($address|type)!="string" or $address=="" or
      ($address|contains("\n") or contains("\t") or contains("@") or contains("/") or contains("?")) or
      ($port|type)!="number" or $port < 1 or $port > 65535 or ($port|floor) != $port)
  then error("invalid endpoint")
  else (if ($address|contains(":")) then "["+$address+"]" else $address end)+":"+($port|tostring) end;
def require_text($v; $field):
  if ($v|type)=="string" and $v!="" then $v else error("missing " + $field) end;
def only_keys($obj; $allowed):
  ($obj|type)=="object" and ((($obj|keys)-$allowed)|length)==0;
def to_record($o; $name; $pool):
  if $o.protocol=="vless" then
    ($o.settings.vnext[0]) as $server |
    ($server.users[0]) as $user |
    ($o.streamSettings) as $ss |
    ($ss.realitySettings) as $reality |
    ($ss.network // "tcp") as $net |
    if ((only_keys($o;["protocol","settings","streamSettings","tag"])|not) or
        (only_keys($o.settings;["vnext"])|not) or
        ($o.settings.vnext|length)!=1 or ($server.users|length)!=1 or
        (only_keys($server;["address","port","users"])|not) or
        (only_keys($user;["id","encryption","flow"])|not) or
        (only_keys($ss;["network","security","realitySettings","tcpSettings","grpcSettings"])|not) or
        (only_keys($reality;["serverName","publicKey","shortId","fingerprint"])|not) or
        ($ss.security != "reality" or ($net!="tcp" and $net!="grpc")) or
        ($net=="tcp" and ($ss.grpcSettings!=null or
            (only_keys($ss.tcpSettings//{};[])|not))) or
        ($net=="grpc" and ($ss.tcpSettings!=null or
            (only_keys($ss.grpcSettings;["serviceName","authority","multiMode"])|not) or
            ($ss.grpcSettings.multiMode//false)!=false or
            ($ss.grpcSettings.authority//"")!="" or ($user.flow//"")!="")))
    then error("unsupported VLESS security, settings or transport") else
      (require_text($user.id; "VLESS UUID")) as $uuid |
      (require_text($reality.serverName; "REALITY SNI")) as $sni |
      (require_text($reality.publicKey; "REALITY public key")) as $pbk |
      (require_text($reality.fingerprint; "REALITY fingerprint")) as $fp |
      (if $net=="grpc" then require_text($ss.grpcSettings.serviceName; "gRPC service name") else "" end) as $svc |
      {section:$pool, name:$name,
       uri:("vless://"+($uuid|encoded)+"@"+hostport($server.address;$server.port)+
       "?encryption="+(($user.encryption//"none")|encoded)+
       (if ($user.flow//"")!="" then "&flow="+($user.flow|encoded) else "" end)+
       "&security=reality&type="+$net+
       (if $net=="grpc" then "&serviceName="+($svc|encoded)+"&mode=gun" else "" end)+
       "&sni="+($sni|encoded)+"&pbk="+($pbk|encoded)+
       (if ($reality.shortId//"")!="" then "&sid="+($reality.shortId|encoded) else "" end)+
       "&fp="+($fp|encoded)+"#"+($name|encoded))}
    end
  elif $o.protocol=="hysteria" then
    ($o.streamSettings) as $ss |
    if ((only_keys($o;["protocol","settings","streamSettings","tag"])|not) or
        (only_keys($o.settings;["address","port","version"])|not) or
        ($o.settings.version//2)!=2 or
        (only_keys($ss;["network","security","hysteriaSettings","tlsSettings","finalmask"])|not) or
        ($ss.network//"hysteria")!="hysteria" or ($ss.security//"tls")!="tls" or
        (only_keys($ss.hysteriaSettings;["auth","version"])|not) or
        ($ss.hysteriaSettings.version//2)!=2 or
        (only_keys($ss.tlsSettings;["serverName","alpn","fingerprint","enableSessionResumption"])|not) or
        ($ss.tlsSettings.enableSessionResumption//false)!=false or
        (only_keys($ss.finalmask//{};["quicParams"])|not) or
        (only_keys($ss.finalmask.quicParams//{};["congestion","debug"])|not) or
        ($ss.finalmask.quicParams.congestion//"bbr")!="bbr" or
        ($ss.finalmask.quicParams.debug//false)!=false)
    then error("unsupported Hysteria2 settings") else
    (require_text($ss.hysteriaSettings.auth; "Hysteria2 auth")) as $auth |
    (require_text($ss.tlsSettings.serverName; "Hysteria2 SNI")) as $sni |
    ($ss.tlsSettings.alpn // []) as $alpn |
    if ($alpn|type)!="array" or any($alpn[]; type!="string" or .=="") then error("invalid Hysteria2 ALPN") else
    {section:$pool, name:$name,
     uri:("hysteria2://"+($auth|encoded)+"@"+hostport($o.settings.address;$o.settings.port)+
          "/?sni="+($sni|encoded)+
          (if ($alpn|length)>0 then "&alpn="+(($alpn|join(","))|encoded) else "" end)+
          (if ($ss.tlsSettings.fingerprint//"")!="" then "&fp="+($ss.tlsSettings.fingerprint|encoded) else "" end)+
          "#"+($name|encoded))}
    end
    end
  else error("unsupported protocol") end;
if type!="array" or (any(.[]; type!="object" or (.outbounds|type)!="array")) then
  error("expected array of Xray profiles")
else
  . as $profiles |
  [ $profiles[] | . as $profile | ($profile.remarks//"") as $remark |
    section($remark) as $pool | select($pool!="") |
    [ $profile.outbounds[] | select(.protocol=="hysteria" or
      (.protocol=="vless" and ((.streamSettings.network//"tcp")=="tcp" or
                               (.streamSettings.network//"tcp")=="grpc"))) ] as $supported |
    range(0; $supported|length) as $i |
    ($remark|clean_name) as $display |
    ("Xray " + $display + (if ($supported|length)>1 then " ("+($i+1|tostring)+")" else "" end)) as $name |
    to_record($supported[$i]; $name; $pool)
  ] as $records |
  ($records|unique_by(.section,.uri)) as $unique |
  if any($unique|group_by(.section,.name)[]; length>1) then
    error("ambiguous duplicate Forkop proxy name")
  else
  {records: $unique,
   skipped_xhttp:([$profiles[]|.outbounds[]?|select(.protocol=="vless" and .streamSettings.network=="xhttp")]|length),
   skipped_unmatched:([$profiles[]|select(section(.remarks//"")=="")]|length),
   source_profiles:($profiles|length)}
  end
end
