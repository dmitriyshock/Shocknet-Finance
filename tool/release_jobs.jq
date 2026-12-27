# Local signing is allowed only after the actual release workflow verified
# the unsigned app. A successful build alone does not qualify.
[.jobs[] | select(.conclusion == "success") | .name] as $completed |
(if $tag == "v1.0.0" then ["verify", "device"]
 else ["verify", "device (smoke)", "device (documents)", "device (backup)"]
 end) as $required |
($required - $completed | length) == 0
