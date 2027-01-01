# Local signing is allowed only after the actual release workflow verified
# the unsigned app. A successful build alone does not qualify.
[.jobs[] | select(.conclusion == "success") | .name] as $completed |
(if $tag == "v1.0.0" then ["verify", "device"]
 elif $tag == "v1.0.1" then ["verify", "device (smoke)", "device (documents)", "device (backup)"]
 else ["verify", "device (smoke)", "device (documents)", "device (backup)",
       "device (export)", "device (statement)", "device (voice)", "device (analytics)", "device (ledger)"]
      + (if $tag == "v1.0.2" then [] else ["device (shares)"] end)
      + (if $tag == "v1.0.2" or $tag == "v1.0.3" then [] else ["device (bank-pdf)"] end)
 end) as $required |
($required - $completed | length) == 0
