# FairPrice

A World of Warcraft addon for **WoW Forever** (client 1.60.1) that replaces Auctionator's always-undercut price with a fair one.

## What it does

- **Pricing:** fills Auctionator's sell box from the 7-day median, the listings ahead of you and how fast the item sells (from [AHledger](https://ahledger.com) and what it learns from your own scans). It never posts below what a vendor pays or too far under the median.
- **Sell-chance target:** aims for a set chance (default 90%) that your stack sells before the auction ends, and warns when an item is a slow seller.
- **FairPrice panel:** a small window docked to the auction house with the price, sell chance, AHledger's verdict and an **Undercut** button (1c under the cheapest listing by someone else).
- **Gear upgrade watcher:** scores auction house gear for your class and spec with a Pawn scale (hit-cap aware), including random-stat greens read from AHledger's full scan, and shows upgrades in a panel (`/fp gear`, `/fp greens`). Hunters and Retribution paladins get leveling lists of their own; other specs use Pawn's scale. Each character has its own AHledger watchlist; ahledger.com still gets all of them.
- **API for BagSaver:** `FairPrice.MeetsSellSpeed(itemID, count, hours)`.

## Install

Copy this folder into `World of Warcraft\_forever_\Interface\AddOns\FairPrice`.

Requires **Auctionator**. Works best with **AHledger** and **Pawn** (both optional).

## Commands

`/fp` shows the full list. Common ones: `/fp options`, `/fp gear`, `/fp greens`, `/fp pawn on|off`, `/fp diag`.
