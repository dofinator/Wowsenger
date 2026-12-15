# Wowsenger 0.4.0

Keep track of several conversations without a big window on your screen.

## New

- **Conversation tabs above your chat.** Every active conversation gets a small tab with its number of new messages. Click a tab to open a small bubble with just that conversation and a message box; click again to close it. Tabs go away by themselves after an hour without anything new.
- **Pin the ones you care about.** Right-click a tab to pin it, close it, open it in the big window or delete the conversation. Middle-click closes a tab.
- **Guild and party/raid chat as conversations.** They show up as tabs with their own count, and you can answer from the bubble. They never pop up or play a sound, and they do not count on the minimap button. Right-click the tab to hide it.
- **Whispers from strangers tidy themselves up.** A whisper conversation with someone who is not a friend, a guild member, in one of your groups or pinned is removed after a day without anything new.
- `/wowsenger tabs` turns the tabs on or off, `/wowsenger tabs reset` puts them back above the chat. Drag the chat icon to move them.

## Changed

- Clicking a new-message popup opens the bubble instead of the big window.
- Battle.net conversations show a gray line where messages written in the Battle.net app while you were out of the game may be missing; the game does not give addons those messages.

## Fixed

- On realms without a realm name, character names were shown with a trailing dash, and whispers, group messages and party invites sent from Wowsenger did not reach the other player.
