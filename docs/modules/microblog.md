### Feeds, posts, comments and reactions

A feed is a pubsub node holding Atom entries (XEP-0472). Two kinds matter:

- A person's microblog: the `urn:xmpp:microblog:0` node on their own PEP
  service (XEP-0277). Contacts get its posts unasked, because we advertise
  `urn:xmpp:microblog:0+notify`. Anyone else is followed with `subscribe`.
- A community's feed: a node on a pubsub service, usually
  `pubsub.<domain>`. `create_feed` makes one, `feeds` lists a service's,
  `feed` reads one's title and models, `subscribe` follows it.

Every call takes `-jid` (the service) and `-node`. Left out, they name the
account's own microblog.

`publish` posts a title, an optional longer content, links, enclosures
(media URLs, from an upload), tags, a reply (`-reply_to`, the answered
post's `uri`) or a repost (`-via`). A new post gets two nodes:

- its comments node, `urn:xmpp:microblog:0:comments/<id>` on
  `pubsub.<domain>`, open to anyone's comments;
- its attachments node (XEP-0470), on the feed's service, for reactions
  and "noticed".

The account follows both, so `<Comment>` and `<Attachments>` arrive for
its own posts. `publish -id` edits a post and keeps its date and comments.
`retract` removes the post and deletes both nodes.

`comment` posts on a post's comments node and follows it. `react` sets the
account's reactions and noticed on a post and keeps attachments it does
not know. `attachments` lists everyone's.

Nothing is stored: `posts` and `comments` read the services, and the
events tell what changes. A post's `verified` says whether its author is
the publisher the service stamped. Treat an unverified author as a claim.

#### A community on a pubsub service

A community is an open node on `pubsub.<domain>`. The server must:

- let users create nodes (ejabberd: `access_createnode`, `all` by default;
  Prosody: `add_permissions = { ["prosody:registered"] = { "pubsub:create-node" } }`
  on the pubsub component);
- take `pubsub#itemreply` `publisher`, so items name who posted (both do);
- allow enough items (Prosody: `pubsub_max_items`, 256 by default;
  ejabberd: `max_items_node`, 1000);
- run a pubsub service at all. Prosody needs `Component "pubsub.<domain>" "pubsub"`.

Members and publishers are then the owner's to set with
`pubsub set_affiliations`. Comments on posts need the same service:
`pubsub.<the poster's domain>` with node creation open.
