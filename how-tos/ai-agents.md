# Using AI agents with ForgeOps

AI agent identities are specialized OAuth 2.0 clients that let AI solutions
interact with your platform securely. Each AI agent gets its own identity,
backed by an IDM `aiagent` managed object, and is governed by an AI agent
privilege (an `aiagentprivilege` object) that controls:

* Which users or groups of users the agent can act on behalf of
* Which applications (resources) the agent can call
* Which scopes the agent can request

AI agents use delegated token exchange (RFC 8693) to swap a token they
already hold for a constrained token. The exchanged token encodes both the
original subject and the acting agent, so every action stays attributable to
the user, when there is one, and to the agent.

Typical use cases:

* A digital assistant acting on behalf of an end user ("on behalf of"
  authentication flow)
* A digital worker running autonomously, with no end user present
  (autonomous AI agent flow)
* Programmatic onboarding of AI clients, such as Model Context Protocol
  (MCP) clients, through dynamic client registration (DCR onboarding flow)

ForgeOps deploys the complete platform: AM, IDM, and the integrated platform
UI. AI agent privileges are stored as IDM managed objects, so AI agents
require a platform deployment. The feature is not available to standalone AM
deployments.

The steps in this how-to configure AI agents in the root realm (shown as
Top Level Realm in the AM admin UI). The feature also works in sub-realms;
see [Using AI agents in a sub-realm](#using-ai-agents-in-a-sub-realm).

In the steps below, replace `<fqdn>` with the FQDN of your deployment (the
value set when you created the environment with `forgeops env`, or
`platform.ingress.hosts` in your Helm values file).

The product configuration that AI agents rely on ships in the AM and IDM
images. Setting the feature flags described below is the only ForgeOps-side
enablement; do not create the `aiagent` or `aiagentprivilege` managed
objects yourself.

## Using AI agents in a sub-realm

In AM, AI agent enablement has two levels: a server-level setting, and the
OAuth 2.0 provider configuration in each realm where you want to use AI
agents. The server-level setting alone does not configure every realm; each
realm where you want to use AI agents also needs its OAuth 2.0 provider to
have AI agents enabled.

ForgeOps sets the server level for the whole deployment, and
`forgeops realm create` prepares the IDM side for the sub-realm it creates:

* The `AM_OAUTH2_AIAGENTS_ENABLED` environment variable described below sets
  the AM server-level AI agents property for the whole deployment, in the
  root realm and in sub-realms alike.
* `forgeops realm create` copies the `aiagent` and `aiagentprivilege` IDM
  managed object definitions into the sub-realm it creates, so the platform
  UI can manage AI agents and AI agent privileges, and AI agent dynamic
  client registration works, in that realm.
* Neither the deployment configuration nor `forgeops realm create` enables
  AI agents on the sub-realm's OAuth 2.0 provider. Do that once per realm as
  described in the AM documentation on
  [AI agents](https://docs.pingidentity.com/pingam/8.1/am-oauth2/ai-agents.html):
  in the AM admin UI, select the realm, open the realm's OAuth2 Provider
  service (create the service in the realm first if it does not exist), and
  select Enable AI Agents on the AI Agents tab.

Sub-realms you create by hand (in the AM admin UI or over the AM REST API)
do not get the IDM managed object definitions. In such a realm, enable AI
agents on the OAuth 2.0 provider as described in the AM documentation, and
note that AI agent dynamic client registration and the platform UI's AI
Agents page require the realm-scoped IDM managed object definitions (the
`aiagent` and `aiagentprivilege` objects that `forgeops realm create`
clones); without them, AI agent registration fails with an access-denied
error when AM tries to create the agent identity in IDM.

To use AI agents in a sub-realm created with `forgeops realm create`, follow
the use case steps in this how-to against that realm instead of the Top
Level Realm. Differences from the root realm flow:

* In the AM admin UI and the platform UI, select the sub-realm in the realm
  selector before you open Services > OAuth2 Provider or create agents and
  applications.
* Token endpoints and introspection endpoints are realm-scoped. Replace
  `realms/root` in the `curl` examples with the realm path; for sub-realm
  `alpha`, the token endpoint is
  `https://<fqdn>/am/oauth2/realms/root/realms/alpha/access_token`.
* The AI agent registration endpoint includes the full realm chain. The AM
  documentation's example registers an agent in sub-realm `alpha` at
  `https://<fqdn>/am/oauth2/realms/root/realms/alpha/aiagent/register`;
  follow the same pattern for your sub-realm. The discovery document
  follows the same realm-path pattern
  (`.../realms/root/realms/alpha/.well-known/oauth-authorization-server/aiagent`).
* Create the sub-realm's test user in the sub-realm, and use a client (web
  app or service) created in that sub-realm.
* After you change the sub-realm's OAuth2 provider configuration, persist it
  the same way as other AM configuration changes: export the configuration
  to a config profile and deploy it as a config container. Configuration
  changes made over the REST API or the admin UI are lost when the AM pods
  restart, because the deployment's file-based configuration takes
  precedence.

The delegated token-exchange and DCR caveats in [Known gaps](#known-gaps)
apply to sub-realms as well.

## Before you begin

To configure and use AI in ForgeOps deployments, you need:

* A ForgeOps deployment.
* The platform deployed, with AM, IDM, and the platform UI. This is the
  default ForgeOps deployment. Product images 8.1.1 and later include the AI
  agent support required by this feature.
* Access to the platform UI at `https://<fqdn>/platform` and AM admin UI at
  `https://<fqdn>/am/ui-admin/` as the `amadmin` user.
* A test user in the Top Level Realm. Create one in the platform UI or pick
  an existing user.
* The AI Agents feature is enabled. It is enabled by default; verify as
  described below.

## How AI Agents is enabled in ForgeOps

AI Agents are enabled by default in both the Helm
chart and the Kustomize base. Enablement is carried by two environment
variables in the `platform-config` ConfigMap:

* `AM_OAUTH2_AIAGENTS_ENABLED`
* `ENABLE_AI_AGENTS`

The AM and platform UI pods read these variables from the `platform-config`
ConfigMap through `envFrom` when they start. There is no console button to
toggle the feature; enablement is part of the deployment configuration.

Verify that the feature is enabled in your deployment:

```bash
kubectl get configmap platform-config -o yaml | grep -i AI_AGENTS
```

Both keys should appear with the value `"true"`. When the feature is
enabled, the AI Agents page appears in the platform UI, and the OAuth2
provider's AI agents configuration is active (in the AM admin UI:
Services > OAuth2 Provider > AI Agents, "AI Agents Enabled" is selected).

Pods only read `envFrom` at startup. If you change the ConfigMap on a
running deployment, restart the workloads that consume it, for example
`kubectl rollout restart deployment/am deployment/admin-ui`. On a fresh
deployment nothing extra is needed.

## Disabling AI Agents

Disabling the feature removes the AI Agents page from the platform UI and
disables the OAuth 2.0 AI agent flows.

### Helm

1. Run `forgeops env` with the `--ai-disable` flag. This writes both
   `AM_OAUTH2_AIAGENTS_ENABLED` and `ENABLE_AI_AGENTS` as `'false'` into
   `helm/<env>/values.yaml`, overriding the chart defaults:

   ```
   forgeops env -e <env> --ai-disable
   ```

2. Redeploy the platform, for example:

   ```
   helm upgrade -i identity-platform identity-platform \
     --repo https://ForgeRock.github.io/forgeops \
     -f helm/<env>/values.yaml -n <namespace>
   ```

3. Verify that the rendered `platform-config` ConfigMap shows `'false'` for
   both keys:

   ```
   kubectl get configmap platform-config -o yaml | grep -i AI_AGENTS
   ```

4. Restart the workloads that consume the `platform-config` ConfigMap. Pods
   read `envFrom` at startup only:

   ```
   kubectl rollout restart deployment/am deployment/admin-ui
   ```

To re-enable AI Agents later, run `forgeops env -e <env> --ai-enable`,
redeploy, and restart the `am` and `admin-ui` deployments again.

### Kustomize

Kustomize-based deployments are deprecated as of ForgeOps 2026.3.2; migrate
to Helm chart-based deployments when you can.

In Kustomize, disable the feature by patching the `platform-config`
ConfigMap to remove both data keys. Removing the keys returns the ConfigMap
to its pre-feature state.

1. Create a JSON6902 patch file, for example
   `kustomize/overlay/<env>/disable-ai-agents.yaml`, that removes both
   data keys:

   ```yaml
   - op: remove
     path: /data/AM_OAUTH2_AIAGENTS_ENABLED
   - op: remove
     path: /data/ENABLE_AI_AGENTS
   ```

2. Reference the patch in the overlay's `kustomization.yaml`:

   ```yaml
   patches:
   - path: disable-ai-agents.yaml
     target:
       kind: ConfigMap
       name: platform-config
   ```

3. Apply the overlay:

   ```
   forgeops apply -e <env>
   ```

   or, with kubectl:

   ```
   kubectl apply -k kustomize/overlay/<env>
   ```

4. Verify that both keys are gone from the ConfigMap:

   ```
   kubectl get configmap platform-config -o yaml | grep -i AI_AGENTS
   ```

5. Restart the workloads that consume the `platform-config` ConfigMap. Pods
   read `envFrom` at startup only:

   ```
   kubectl rollout restart deployment/am deployment/admin-ui
   ```

## Use case 1: Configure an "on behalf of" authentication flow

In this flow a digital assistant acts on behalf of an end user. The
assistant authenticates the user, obtains a token for the user, then
exchanges that token for a delegated token it can use to call the
application. The delegated token carries both the user's and the agent's
identity.

### Task 1: Configure the OAuth 2.0 provider service

1. In the AM admin UI (`https://<fqdn>/am/ui-admin/`), log in as `amadmin`,
   select the Top Level Realm, and open Services > OAuth2 Provider.
2. On the Advanced tab, in Grant Types, select
   `urn:ietf:params:oauth:grant-type:token-exchange` (Token Exchange). The
   shipped ForgeOps configuration does not include token exchange, so you
   must select it.
3. For the demo in this task, also select Resource Owner Password
   Credentials. In production, prefer the Authorization Code grant; the
   password grant is used here only to keep the example short.
4. Click Save Changes.

### Task 2: Create and configure a custom OAuth 2.0 application

The application represents the resource the AI agent calls on the user's
behalf.

1. In the platform UI (`https://<fqdn>/platform`), go to Applications >
   Custom Application.
2. Choose OIDC - OpenId Connect, click Next, choose Web, then click Next.
3. Enter a name (for example, `Digital Assistant Web App`) and owners, then
   click Next.
4. Enter a client ID (alphanumeric characters, dashes, and underscores; for
   example, `digital-assistant-web-app`) and a client secret, then click
   Create Application. Record the secret; it is shown only once.
5. Open the application and go to its Sign On tab:
   1. In Grant Types, add Resource Owner Password Credentials.
   2. In Scopes, add the scopes the application uses, for example
      `openid read-data write-data admin-action`.
   3. Under Show Advanced Settings, on the Authentication tab, set Token
      Endpoint Authentication Method to `client_secret_post`.
6. Save.

### Task 3: Create and configure the AI agent

Create AI agents in the platform UI, not in the AM admin UI.

1. In the platform UI, open the AI Agents page and click Add AI Agent.
2. Name the agent (for example, `Digital Assistant AI Agent`) and set its
   client ID (for example, `digital-assistant-ai-agent`). Record the agent's
   client secret; you need it when the agent calls the token endpoint.
3. Open the agent and go to its Access tab:
   1. Under Show Advanced Settings, on the Advanced tab, set Grant Types to
      `urn:ietf:params:oauth:grant-type:token-exchange`, and set Token
      Endpoint Authentication Method to `client_secret_post`.
   2. On the OAuth2 Provider Overrides tab, select Enable OAuth2 Provider
      Overrides, Use Client-Side Access & Refresh Tokens, and Accept
      Audience Parameters in Token Exchange Requests.
   3. On the Applications tab, click Add Application, select
      `digital-assistant-web-app` as the Resource, and save.
   4. On the same tab, set Subjects (and, if you use them, Subject Groups)
      to the users the agent may act on behalf of.
   5. In Permissions, limit the scopes the agent can request. For delegated
      access, restrict the agent to what it needs; for example,
      `read-data`. Leave Permissions empty to let the agent use the
      application's scopes, which suits human-in-the-loop workflows.
4. Save.

### Task 4: Test the flow

Request an access token for the end user with the password grant:

```bash
curl --request POST 'https://<fqdn>/am/oauth2/realms/root/access_token' \
  --header 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=password' \
  --data-urlencode 'username=<end-user-username>' \
  --data-urlencode 'password=<end-user-password>' \
  --data-urlencode 'client_id=digital-assistant-web-app' \
  --data-urlencode 'client_secret=<web-app-client-secret>' \
  --data-urlencode 'scope=openid read-data write-data admin-action'
```

Introspect the token:

```bash
curl 'https://<fqdn>/am/oauth2/realms/root/tokeninfo?access_token=<end-user-access-token>'
```

Key fields in the response:

* `client_id`: the application's client ID (`digital-assistant-web-app`)
* `grant_type`: `password`
* `scope`: the requested scopes

The exact identity claims vary with the token type. For example, a
client-side (stateless) token also includes `sub` and `aud`. Verify these on
the exchanged token below, where they demonstrate the delegated identity.

Exchange the user's token for a delegated token, authenticating as the AI
agent:

```bash
curl --request POST 'https://<fqdn>/am/oauth2/realms/root/access_token' \
  --header 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=urn:ietf:params:oauth:grant-type:token-exchange' \
  --data-urlencode 'subject_token=<end-user-access-token>' \
  --data-urlencode 'subject_token_type=urn:ietf:params:oauth:token-type:access_token' \
  --data-urlencode 'client_id=digital-assistant-ai-agent' \
  --data-urlencode 'client_secret=<ai-agent-client-secret>' \
  --data-urlencode 'audience=digital-assistant-web-app' \
  --data-urlencode 'scope=read-data'
```

The exchange requires the subject token to carry a `may_act` claim that
authorizes the agent. Current AM images perform this check using the AI
agent privilege configured above. If an older image returns `Subject token
does not allow this impersonation`, see [Known gaps](#known-gaps).

Introspect the exchanged token. Key claims:

* `sub`: still the end user's UUID; the token represents the user
* `aud`: includes both `digital-assistant-ai-agent` and
  `digital-assistant-web-app`. The application appears because Accept
  Audience Parameters in Token Exchange Requests is enabled; without it,
  `aud` contains only the agent's client ID.
* `act.sub`: the AI agent's client ID, proving the agent acted on the
  user's behalf
* `grant_type`: `urn:ietf:params:oauth:grant-type:token-exchange`

## Use case 2: Configure an autonomous AI agent flow

In this flow a digital worker acts with no end user present. The agent gets
its own access token with the client credentials grant, then exchanges that
token for a scoped token to call the target application.

### Task 1: Configure the OAuth 2.0 provider service

1. In the AM admin UI (`https://<fqdn>/am/ui-admin/`), log in as `amadmin`,
   select the Top Level Realm, and open Services > OAuth2 Provider.
2. On the Advanced tab, in Grant Types, select Client Credentials and
   `urn:ietf:params:oauth:grant-type:token-exchange` (Token Exchange). The
   shipped ForgeOps configuration does not include token exchange, so you
   must select it.
3. Click Save Changes.

### Task 2: Create and configure a custom OAuth 2.0 application

The application is the API the agent calls; for example, a logs API.

1. In the platform UI, go to Applications > Custom Application.
2. Choose OIDC - OpenId Connect, click Next, choose Service, then click
   Next.
3. Enter a name (for example, `Web Server Logs API App`) and owners, then
   click Next.
4. Enter a client ID (for example, `web-server-logs-api-app`) and a client
   secret, then click Create Application. Record the secret; it cannot be
   viewed later.
5. Open the application and, on its Sign On tab, add the application's
   scopes to Scopes; for example, `logs-read logs-search`.
6. Save.

### Task 3: Create and configure the AI agent

1. In the platform UI, open the AI Agents page and click Add AI Agent.
2. Name the agent (for example, `Bot Traffic Analyzer Agent`) and set its
   client ID (for example, `bot-traffic-analyzer-agent`). Record the agent's
   client secret.
3. Open the agent and go to its Access tab:
   1. On the Core tab, set Scopes to the agent's own scopes; for example,
      `monitor-system`.
   2. Under Show Advanced Settings, on the Advanced tab, set Grant Types to
      `urn:ietf:params:oauth:grant-type:token-exchange` and
      `client_credentials`, and set Token Endpoint Authentication Method to
      `client_secret_post`.
   3. On the OAuth2 Provider Overrides tab, select Enable OAuth2 Provider
      Overrides, Use Client-Side Access & Refresh Tokens, and Accept
      Audience Parameters in Token Exchange Requests.
   4. On the Applications tab, click Add Application, select
      `web-server-logs-api-app` as the Resource, and save.
   5. Leave Subjects and Subject Groups empty; the agent acts
      autonomously, not on behalf of any user.
   6. In Permissions, set the scopes the agent can request with the
      application; for example, `logs-read logs-search`. Restricting the
      scopes is the recommended least-privilege configuration.
4. Save.

### Task 4: Test the flow

Get an access token for the agent itself with the client credentials grant:

```bash
curl --request POST 'https://<fqdn>/am/oauth2/realms/root/access_token' \
  --header 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=client_credentials' \
  --data-urlencode 'client_id=bot-traffic-analyzer-agent' \
  --data-urlencode 'client_secret=<ai-agent-client-secret>' \
  --data-urlencode 'scope=monitor-system'
```

Introspect the token:

```bash
curl 'https://<fqdn>/am/oauth2/realms/root/tokeninfo?access_token=<ai-agent-access-token>'
```

Key claims: `sub` and `aud` are both the agent's client ID
(`bot-traffic-analyzer-agent`), and `grant_type` is
`client_credentials`.

Exchange the agent's token for a scoped token to call the application:

```bash
curl --request POST 'https://<fqdn>/am/oauth2/realms/root/access_token' \
  --header 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=urn:ietf:params:oauth:grant-type:token-exchange' \
  --data-urlencode 'subject_token=<ai-agent-access-token>' \
  --data-urlencode 'subject_token_type=urn:ietf:params:oauth:token-type:access_token' \
  --data-urlencode 'client_id=bot-traffic-analyzer-agent' \
  --data-urlencode 'client_secret=<ai-agent-client-secret>' \
  --data-urlencode 'audience=web-server-logs-api-app' \
  --data-urlencode 'scope=logs-read logs-search'
```

The same `may_act` gate applies as in use case 1. If an older image returns
`Subject token does not allow this impersonation`, see
[Known gaps](#known-gaps).

Introspect the exchanged token. Key claims:

* `sub`: the agent's client ID. In an autonomous flow both `sub` and
  `act.sub` are the agent; to tell an autonomous flow from an "on behalf
  of" flow, check whether `sub` is a user UUID or an agent client ID.
* `aud`: includes both the agent's client ID and the application's client
  ID. The application appears because Accept Audience Parameters in Token
  Exchange Requests is enabled; without it, `aud` contains only the
  agent's client ID.
* `grant_type`: `urn:ietf:params:oauth:grant-type:token-exchange`
* `scope`: the exchanged scopes

## Use case 3: Configure a DCR onboarding flow

Dynamic client registration (DCR) lets AI solutions register OAuth 2.0
clients at runtime, without manual administrative intervention. Alongside
the standard registration endpoint (`/register`), AM exposes an AI
agent-specific registration endpoint (`/aiagent/register`). DCR is key to
Model Context Protocol (MCP) authorization, letting AI clients be onboarded
dynamically with suitable permissions.

### Task 1: Configure the OAuth 2.0 provider service

1. In the AM admin UI (`https://<fqdn>/am/ui-admin/`), log in as `amadmin`,
   select the Top Level Realm, and open Services > OAuth2 Provider.
2. On the Advanced tab:
   1. In Grant Types, select Client Credentials if it is not already
      selected.
   2. Set Client Registration Scope Allowlist to the scopes AI solutions
      may request at registration.
3. On the Client Dynamic Registration tab, select Allow Open Dynamic Client
   Registration.
4. Click Save Changes.

### Task 2: Create a DCR script

1. In the AM admin UI, select the Top Level Realm and open Scripts.
2. Click New Script.
3. Enter a name (for example, `AI Agent Dynamic Client Registration
   Script`), set Script Type to OAuth2 Dynamic Client Registration, and
   click Create.
4. In the editor, enter the following script:

```javascript
if (operation === "CREATE" && clientIdentity.isAIAgent()) {
  clientIdentity.setAttribute("providerOverridesEnabled", ["true"]);
  clientIdentity.setAttribute("statelessTokensEnabled", ["true"]);
  clientIdentity.setAttribute("acceptAudienceParametersInTokenExchangeRequests", ["true"]);
  clientIdentity.setAttribute("AgentType", clientIdentity.getAttributeValues("AgentType"));
  clientIdentity.setAttribute("aiAgentIdentityUid", clientIdentity.getAttributeValues("aiAgentIdentityUid"));
  clientIdentity.store();
}
```

The script runs when a client registers through the AI agent registration
endpoint:

* `providerOverridesEnabled`: lets the registered client carry its own
  OAuth 2.0 provider overrides.
* `statelessTokensEnabled`: issues self-contained (client-side) tokens that
  validate without a store lookup, suited to high-volume machine traffic.
* `acceptAudienceParametersInTokenExchangeRequests`: honors the audience
  parameter in token exchange requests.
* The last two lines copy `AgentType` and `aiAgentIdentityUid` through to
  the registered client, keeping it marked as an AI agent identity.
  Clients registered through the AI agent registration endpoint require
  these attributes.

5. Back in Services > OAuth2 Provider, on the Client Dynamic Registration
   tab, select the script in Dynamic Client Registration Script.
6. Click Save Changes.

### Task 3: Discover the AI agent registration endpoint

The ordinary OIDC discovery document
(`https://<fqdn>/am/oauth2/realms/root/.well-known/openid-configuration`)
does not advertise the AI agent registration endpoint. Use the OAuth 2.0
authorization server metadata endpoint (RFC 8414) instead, appending
`aiagent` to the realm path:

```bash
curl 'https://<fqdn>/am/oauth2/realms/root/.well-known/oauth-authorization-server/aiagent'
```

Read `registration_endpoint` from the response. It should be
`https://<fqdn>/am/oauth2/aiagent/register`. Always take the endpoint from
the discovery response rather than hardcoding it.

### Task 4: Register the dynamic client

```bash
curl --request POST 'https://<fqdn>/am/oauth2/aiagent/register' \
  --header 'Authorization: Bearer <access-token-of-calling-client>' \
  --header 'Content-Type: application/json' \
  --data '{
    "grant_types": ["client_credentials"],
    "response_types": ["token"],
    "redirect_uris": ["https://example.com/callback"],
    "scopes": ["data-read", "data-write"],
    "client_name": "Retail Chatbot",
    "token_endpoint_auth_method": "client_secret_post"
  }'
```

Notes:

* The ForgeOps DCR endpoint requires a valid access token from the calling
  AI solution (send it as a Bearer token); obtain one before registering,
  for example with the password grant as in use case 1, Task 4.
* You cannot set `client_id` in the payload; the server generates it.
* `token_endpoint_auth_method: client_secret_post` makes the client
  confidential; it sends its credentials in the POST body of token
  requests.
* Record the returned `client_id` and `client_secret`.
* Optionally, configure an application privilege for the dynamic client in
  the platform UI.

### Task 5: Get an access token for the dynamic client

```bash
curl --request POST 'https://<fqdn>/am/oauth2/realms/root/access_token' \
  --header 'Content-Type: application/x-www-form-urlencoded' \
  --data-urlencode 'grant_type=client_credentials' \
  --data-urlencode 'client_id=<dynamic-client-id>' \
  --data-urlencode 'client_secret=<dynamic-client-secret>' \
  --data-urlencode 'scope=data-read'
```

Introspect the token:

```bash
curl 'https://<fqdn>/am/oauth2/realms/root/tokeninfo?access_token=<dynamic-client-access-token>'
```

Key claims in the response:

* `sub`: the client's own ID; the token subject is the client itself
* `aud`: the client's ID; the token is for the client's own use
* `grant_type`: `client_credentials`
* `cts`: `OAUTH2_STATELESS_GRANT`; the token is stateless
* `scope`: the requested scopes

## Known gaps

These gaps are version-specific. Check them against your release before
following the use case steps.

**Token exchange can be blocked by the may-act check in older AM images.**
This was observed on 2026-12-02: the shipped OAuth2 may-act script was empty,
subject tokens carried no `may_act` claim, and the default verifier rejected
exchanges with `Subject token does not allow this impersonation`, even when
an AI agent privilege existed in IDM. On 2026-12-16, both delegated and
autonomous exchanges succeeded on AM 8.1.2 after the configuration above,
without a custom may-act script. If this error occurs, verify your image
version and AI agent privilege. On affected images, configure a may-act
script that grants `may_act` based on the AI agent privileges stored in IDM
(for the scripting API, see the AM documentation on the may act script).

**The OAuth2 provider's shipped configuration lacks the token-exchange
grant type.** Task 1 of each delegated flow is a required step, not a
verification step.

**Changes to the OAuth2 Provider service configuration do not persist when
made over the REST API on a ForgeOps deployment.** The deployment's
file-based configuration overrides the service configuration; REST changes
are accepted but silently dropped. Make provider changes in the AM admin
UI, then export the configuration to a local config profile and deploy it
as a config container to persist it across pod restarts, as described in
the ForgeOps documentation on persisting custom AM configuration.

## Troubleshooting

Token exchange fails with `Unsupported Grant Type`. The token-exchange
grant type is not selected in the OAuth2 Provider service. Perform Task 1
of the delegated flow you are following.

Token exchange fails with `Subject token does not allow this
impersonation`. See the may-act gap in [Known gaps](#known-gaps).

Token exchange fails with `Invalid token exchange` and an
`Unknown/invalid scope(s)` cause. The AI agent client does not list the
requested scopes. Add them to the agent (in the platform UI, the agent's
Access tab) or restrict the exchange to scopes the agent already has.

The AI agent DCR endpoint (`/am/oauth2/aiagent/register`) rejects the
registration with `Access Token not valid`. The DCR endpoint requires a
valid access token from the calling AI solution: obtain an access token for
the end user (or the calling client) first and send it as a Bearer token.

Saving an AI agent in the platform UI fails with "OAuth 2.0 for AI Agents
is not enabled". The feature flags are not present on the AM pods, or the
pods have not picked them up. Check the `platform-config` ConfigMap as
described in [How AI Agents is enabled in ForgeOps](#how-ai-agents-is-enabled-in-forgeops).
If the variables are missing, add them to your deployment configuration as described in
[Using custom ENV vars with ForgeOps](custom-envs.md). Restart the consuming
workloads after any ConfigMap change; pods read `envFrom` only at startup,
so the restart is required even though the ConfigMap is already updated (for
example, `kubectl rollout restart deployment/am deployment/admin-ui`).

The AI Agents page is missing from the platform UI. The feature is disabled
in your deployment, or your product images are older than 8.1.1 and do not
include AI agent support. Upgrade and enable the feature as described
above.

The feature is not available in a sub-realm. Each realm needs its OAuth 2.0
provider to have AI agents enabled; enable it as described in the AM
documentation on AI agents, and see
[Using AI agents in a sub-realm](#using-ai-agents-in-a-sub-realm) for the
ForgeOps-side setup that `forgeops realm create` provides. AI agents
configured in the root realm are not visible from a sub-realm: create the
agent again in the sub-realm.

The platform UI misbehaves when editing AI agent privileges. The same
objects can be managed over the IDM REST API: `managed/aiagent` and
`managed/aiagentprivilege`.
