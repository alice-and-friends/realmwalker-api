# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

# Tests skip the login (ApiController#authorize), so these requests run as if in development. The tokens are really
# decoded, with a key made here in place of Auth0's; nothing goes over the network.
class Api::V1::AuthorizationTest < ActionDispatch::IntegrationTest
  KEY = OpenSSL::PKey::RSA.new(2048)
  OTHER_KEY = OpenSSL::PKey::RSA.new(2048)
  KID = 'test-key'

  setup do
    @user = User.first
    @user.update!(email: 'jane@example.com')
  end

  def token(key: KEY, **claims)
    payload = { iss: Auth0Helper.domain_url, aud: ENV.fetch('AUTH0_AUDIENCE'), sub: 'auth0|test', exp: 1.hour.from_now.to_i }
    JWT.encode(payload.merge(claims), key, 'RS256', kid: KID)
  end

  def key_set
    auth0_answer(Net::HTTPOK, 200, { keys: [JWT::JWK.new(KEY, KID).export] }.to_json)
  end

  def auth0_answer(type, code, body)
    type.new('1.1', code.to_s, '').tap { |answer| answer.define_singleton_method(:body) { body } }
  end

  def get_me(authorization, jwks: key_set, auth0_user: -> { flunk 'asked Auth0 who a rejected token belongs to' })
    Rails.stub(:env, ActiveSupport::StringInquirer.new('development')) do
      Auth0Helper.stub(:jwks, jwks) do
        Auth0Helper.stub(:get_user, ->(_token) { auth0_user.call }) do
          capture_io { get '/api/v1/users/me', headers: generate_headers.merge('Authorization' => authorization).compact }
        end
      end
    end
  end

  def assert_unauthorized(message)
    assert_response :unauthorized
    assert_equal({ 'message' => message }, response.parsed_body)
  end

  test 'a valid token is accepted' do
    get_me "Bearer #{token}", auth0_user: -> { [Auth0UserData.new({ email: @user.email, sub: 'auth0|test', given_name: 'Jane', family_name: 'Doe' }), nil] }
    assert_response :ok
    assert_equal @user.id, response.parsed_body['id']
  end

  test 'a missing token gives 401' do
    get_me nil
    assert_unauthorized 'Token missing'
  end

  test 'a malformed token gives 401' do
    ['', 'garbage', 'a.b.c', '..', '!!.??.%%', token[0..-20], "#{token}.x"].each do |malformed|
      get_me "Bearer #{malformed}"
      assert_unauthorized 'Bad credentials'
    end
  end

  test 'an expired token gives 401, also one that was used to log in before' do
    expired = token(exp: 1.minute.ago.to_i)
    get_me "Bearer #{expired}"
    assert_unauthorized 'Bad credentials'

    @user.update!(access_token: expired, access_token_expires_at: 1.minute.ago)
    get_me "Bearer #{expired}"
    assert_unauthorized 'Bad credentials'
  end

  test 'a token signed with the wrong key gives 401' do
    get_me "Bearer #{token(key: OTHER_KEY)}"
    assert_unauthorized 'Bad credentials'
  end

  test 'a token from another issuer or for another API gives 401' do
    [token(iss: 'https://example.com/'), token(aud: 'other')].each do |wrong|
      get_me "Bearer #{wrong}"
      assert_unauthorized 'Bad credentials'
    end
  end

  # Not 401: the token may be fine, so the client shouldn't log the player out
  test 'when the keys of Auth0 cannot be fetched, the token is not accepted' do
    get_me "Bearer #{token}", jwks: auth0_answer(Net::HTTPServiceUnavailable, 503, '')
    assert_response :internal_server_error
    assert_equal({ 'message' => 'Unable to verify credentials' }, response.parsed_body)
  end
end
