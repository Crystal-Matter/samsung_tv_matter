require "spec"
require "../src/samsung_tv_matter"

# Poll *block* until it returns truthy, or fail after *timeout*. Needed because
# the Matter device runs controller actions in their own fibers (TV power-off
# blocks for seconds on real hardware).
def wait_until(timeout : Time::Span = 2.seconds, &)
  deadline = Time.instant + timeout
  until yield
    raise "condition not met within #{timeout}" if Time.instant > deadline
    sleep 5.milliseconds
  end
end
