require "test_helper"

class HomeControllerTest < ActionDispatch::IntegrationTest
  test "unauthenticated visitor is redirected to sign-in" do
    get root_path
    assert_redirected_to new_session_path
  end

  test "signed-in user sees home" do
    user = User.create!(name: "Leo Demo", email_address: "leo@example.com", password: "secret123")
    post session_path, params: { email_address: user.email_address, password: "secret123" }
    get root_path
    assert_response :success
    assert_match "Leo Demo", response.body
  end
end
