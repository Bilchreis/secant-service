defmodule SecantService.Accounts do
  @moduledoc "The Ash domain for user accounts: users, their API keys and auth tokens."

  use Ash.Domain, otp_app: :secant_service, extensions: [AshAdmin.Domain]

  admin do
    show? true
  end

  resources do
    resource SecantService.Accounts.Token
    resource SecantService.Accounts.User
    resource SecantService.Accounts.ApiKey
  end
end
