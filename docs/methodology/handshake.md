# Why a handshake can't be decrypted

A recorded TLS handshake and the server's certificate don't contain the key that encrypts the traffic. Neither does anything else that crosses the network.

## What a certificate is

It holds the server's name, its public key and the signature of an authority. The server sends it to everyone who connects. It proves who the server is.

The matching private key stays on the server. Even that key wouldn't open a modern recording, as the next part shows.

## What happens in a handshake

1. App and server each make up a secret number for this one connection.
2. Each sends a value calculated from its number. An observer sees both values.
3. Each combines its own number with the other's value. Both arrive at the same key.
4. The server signs the exchange with its private key, to prove that it is the one answering.

An observer has both values from step 2 but neither number, and can't calculate the key from that. This is the Diffie-Hellman exchange. After the connection, both sides throw their numbers away, so stealing the server's private key later doesn't help either. That is called forward secrecy.

[TLS 1.3](https://www.rfc-editor.org/rfc/rfc8446) always works like this. Some old TLS 1.2 servers still let the app encrypt the secret to the server's public key. Such a recording can be opened with the server's private key, which only its owner has.

## What the pieces are good for

| You have | You learn | Opens the traffic |
|---|---|---|
| Recorded handshake | Server name, TLS version, offered ciphers | No |
| Server certificate | Who runs the server, who vouches for it, when it changed | No |
| Pin from the app | Which key the app insists on | No |
| Client certificate and its private key from the app | You may be able to connect to the server as the app does | No |
| Server's private key | Lets someone impersonate the server | Only old connections without forward secrecy |
| Session secrets of one connection | | Yes, that connection |

## What does work

You need to be one end of the connection, or get the key from one end.

| Way | How | State |
|---|---|---|
| [Your own certificate](../methods/interception.md#tls-interception) | The app connects to Backchatter, and Backchatter to the server. Each side has its own key | <span class="is-ok">Works</span> when the app accepts your certificate |
| [Test copy](../methods/certificates.md#test-copy) or [clone](../methods/certificates.md#clone) | Changes the app so that it accepts your certificate | <span class="is-wait">Being tested</span> |
| [System certificate](../methods/certificates.md#system-certificate) | On a rooted phone, puts yours among Android's own | <span class="is-no">Never run on one</span> |
| [TLS key log](../methods/interception.md#tls-key-log) | One end writes down its session secrets, and the recording opens with them | <span class="is-wait">Import only.</span> Getting the keys is planned |

That is why the app asks you to install a certificate of its own. The certificates it collects from apps and servers tell you what an app trusts, which decides whether yours will be accepted.
