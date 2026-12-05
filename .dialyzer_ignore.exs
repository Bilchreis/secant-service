# Warnings Dialyzer reports that are expected. Each entry says why.
[
  # From the code ash_authentication_phoenix's controller macro injects.
  {"lib/ash_authentication_phoenix/controller.ex", :unknown_type},
  # A test system definition whose view/1 breaks its contract on purpose.
  {"test/support/systems/bad_view.ex", :callback_type_mismatch}
]
