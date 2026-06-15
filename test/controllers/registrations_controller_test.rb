require "test_helper"

class RegistrationsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  test "signup with valid details creates a user and signs in" do
    assert_difference("User.count", 1) do
      post registration_path, params: {
        user: {
          name: "Ana Demo",
          email_address: "ana@example.com",
          password: "secret123",
          password_confirmation: "secret123"
        }
      }
    end
    assert_redirected_to root_path
    follow_redirect!
    assert_response :success
  end

  test "signup enqueues exactly one wallet provisioning job" do
    assert_enqueued_jobs 1, only: Solrengine::Sdp::ProvisionWalletJob do
      post registration_path, params: {
        user: {
          name: "Ana Demo",
          email_address: "ana@example.com",
          password: "secret123",
          password_confirmation: "secret123"
        }
      }
    end
  end

  test "signup with an already-taken email re-renders with errors and provisions nothing" do
    User.create!(name: "First Ana", email_address: "ana@example.com", password: "secret123")

    assert_no_difference("User.count") do
      assert_enqueued_jobs 0, only: Solrengine::Sdp::ProvisionWalletJob do
        post registration_path, params: {
          user: {
            name: "Second Ana",
            email_address: "ana@example.com",
            password: "secret123",
            password_confirmation: "secret123"
          }
        }
      end
    end
    assert_response :unprocessable_entity
    assert_match(/already been taken/i, response.body)
  end

  test "signup with mismatched passwords re-renders with errors" do
    assert_no_difference("User.count") do
      post registration_path, params: {
        user: {
          name: "Ana Demo",
          email_address: "ana@example.com",
          password: "secret123",
          password_confirmation: "different"
        }
      }
    end
    assert_response :unprocessable_entity
  end

  test "signup without name re-renders with errors" do
    assert_no_difference("User.count") do
      post registration_path, params: {
        user: {
          name: "",
          email_address: "ana@example.com",
          password: "secret123",
          password_confirmation: "secret123"
        }
      }
    end
    assert_response :unprocessable_entity
  end
end
