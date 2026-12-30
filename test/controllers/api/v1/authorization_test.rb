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

  def token(key: KEY, kid: KID, **claims)
    payload = { iss: Auth0Helper.domain_url, aud: ENV.fetch('AUTH0_AUDIENCE'), sub: 'auth0|test', exp: 1.hour.from_now.to_i }
    JWT.encode(payload.merge(claims), key, 'RS256', kid: kid)
  end

  def key_set
    auth0_answer(Net::HTTPOK, 200, { keys: [JWT::JWK.new(KEY, KID).export] }.to_json)
  end

  def auth0_answer(type, code, body)
    type.new('1.1', code.to_s, '').tap { |answer| answer.define_singleton_method(:body) { body } }
  end

  # jwks and userinfo: what Auth0 answers, or the error that connecting to it raises
  def get_me(authorization, jwks: key_set, userinfo: -> { flunk 'asked Auth0 who a rejected token belongs to' })
    answer = ->(result) { ->(*_args, **_options) { result.respond_to?(:call) ? result.call : result } }
    Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new('development')) do
      Net::HTTP.stub(:get_response, answer.call(jwks)) do
        Net::HTTP.stub(:start, answer.call(userinfo)) do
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
    profile = { email: @user.email, sub: 'auth0|test', given_name: 'Jane', family_name: 'Doe' }
    get_me "Bearer #{token}", userinfo: auth0_answer(Net::HTTPOK, 200, profile.to_json)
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

  test 'a token that names an unknown key gives 401' do
    get_me "Bearer #{token(kid: 'unknown')}"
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

  test 'a token that Auth0 no longer accepts, e.g. after a revoked login, gives 401' do
    [[Net::HTTPUnauthorized, 401], [Net::HTTPForbidden, 403]].each do |type, code|
      get_me "Bearer #{token}", userinfo: auth0_answer(type, code, 'Unauthorized') # Not JSON
      assert_unauthorized 'Bad credentials'
    end
  end

  test 'too many requests to Auth0 gives 429' do
    get_me "Bearer #{token}", userinfo: auth0_answer(Net::HTTPTooManyRequests, 429, 'Too Many Requests')
    assert_response :too_many_requests
    assert_equal({ 'message' => 'Too many requests' }, response.parsed_body)
  end

  # Not 401: the token may be fine, so the client shouldn't log the player out
  test 'when Auth0 fails or cannot be reached, the token is not accepted and the answer is 500' do
    failures = [
      auth0_answer(Net::HTTPServiceUnavailable, 503, '<html>'),
      auth0_answer(Net::HTTPOK, 200, '<html>'),
      -> { raise SocketError },
      -> { raise Errno::ECONNREFUSED },
      -> { raise Net::OpenTimeout },
      -> { raise Net::ReadTimeout },
      -> { raise OpenSSL::SSL::SSLError },
      -> { raise EOFError },
      -> { raise Net::HTTPHeaderSyntaxError },
    ]
    broken_key = auth0_answer(Net::HTTPOK, 200, { keys: [{ kty: 'RSA', kid: KID }] }.to_json)
    failures.flat_map { |failure| [{ jwks: failure }, { userinfo: failure }] }.push({ jwks: broken_key }).each do |failing|
      get_me "Bearer #{token}", **failing
      assert_response :internal_server_error
      assert_equal({ 'message' => 'Unable to verify credentials' }, response.parsed_body)
    end
    assert_nil @user.reload.access_token
  end
end
