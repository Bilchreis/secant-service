# Warnings Dialyzer reports that are expected. Each entry says why.
[
  # Struct plots have their own builder; this callback raises on purpose.
  {"lib/secant_service/plot_db/dtypes/struct.ex", :no_return},
  # From the code ash_authentication_phoenix's controller macro injects.
  {"lib/ash_authentication_phoenix/controller.ex", :unknown_type},
  # A test system definition whose view/1 breaks its contract on purpose.
  {"test/support/systems/bad_view.ex", :callback_type_mismatch}
]
