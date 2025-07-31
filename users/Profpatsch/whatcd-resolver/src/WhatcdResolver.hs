{-# LANGUAGE DeriveAnyClass #-}
{-# LANGUAGE QuasiQuotes #-}

module WhatcdResolver where

import AppT
import Arg
import Builder
import Comparison
import Conduit (ConduitT)
import Conduit qualified
import Control.Monad.Logger.CallStack
import Control.Monad.Reader
import Data.Aeson qualified as Json
import Data.Aeson.BetterErrors qualified as Json
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as ByteString
import Data.CaseInsensitive (CI)
import Data.Conduit ((.|))
import Data.Error.Tree
import Data.HashMap.Strict qualified as HashMap
import Data.List qualified as List
import Data.List.NonEmpty qualified as NonEmpty
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Pool qualified as Pool
import Data.Set qualified as Set
import Data.Text qualified as Text
import Data.Time (UTCTime, getCurrentTime)
import Database.PostgreSQL.Simple qualified as Postgres
import Database.PostgreSQL.Simple.Types (Only (..), PGArray (PGArray))
import Database.Postgres.Temp qualified as TmpPg
import FieldParser (FieldParser)
import FieldParser qualified as Field
import GHC.Records (HasField (..))
import Html qualified
import Http
import IHP.HSX.QQ (hsx)
import IHP.HSX.ToHtml ()
import Json qualified
import Json.Enc (Enc)
import Json.Enc qualified as Enc
import JsonLd
import Label
import Multipart2 (MultipartParseT)
import Multipart2 qualified as Multipart
import MyLabel
import MyPrelude
import Network.HTTP.Client.Conduit qualified as Http
import Network.HTTP.Simple qualified as Http
import Network.HTTP.Types
import Network.HTTP.Types qualified as Http
import Network.Wai (ResponseReceived)
import Network.Wai qualified as Wai
import Network.Wai.Handler.Warp qualified as Warp
import Network.Wai.Parse (parseContentType)
import OpenTelemetry.Attributes qualified as Otel
import OpenTelemetry.Trace qualified as Otel hiding (getTracer, inSpan, inSpan')
import OpenTelemetry.Trace.Core qualified as OtelCore
import OpenTelemetry.Trace.Monad qualified as Otel
import Parse (Parse)
import Parse qualified
import Postgres.Decoder qualified as Dec
import Postgres.MonadPostgres
import Pretty
import Redacted
import RunCommand (runCommandExpect0)
import System.Directory qualified as Dir
import System.Directory qualified as Xdg
import System.Environment qualified as Env
import System.FilePath ((</>))
import Text.Blaze.Html (Html)
import Text.Blaze.Html.Renderer.Utf8 qualified as Html
import Text.Blaze.Html5 qualified as Html
import Text.Blaze.Internal qualified as HtmlI
import Tool (readTool, readTools)
import Transmission
import UnliftIO hiding (Handler)
import UnliftIO.Async qualified as Async
import UnliftIO.Concurrent (threadDelay)
import Prelude hiding (span)

main :: IO ()
main =
  runAppWith
    ( do
        -- todo: trace that to the init functions as well
        Otel.inSpan "whatcd-resolver main function" Otel.defaultSpanArguments $ do
          _ <- runTransaction migrate
          htmlUi
    )
    <&> first showToError
    >>= expectIOError "could not start whatcd-resolver"

htmlUi :: AppT IO ()
htmlUi = do
  uniqueRunId <-
    runTransaction $
      querySingleRowWith
        [sql|
            SELECT gen_random_uuid()::text
        |]
        ()
        (Dec.fromField @Text)

  ourHtmlIntegrities <- prefetchHtmlIntegrities

  (counterHtmlM, counterHandler, _counterAsync) <- testCounter (label @"endpoint" "counter")

  withRunInIO $ \runInIO -> Warp.run 9093 $ \req respondOrig -> do
    let catchAppException act =
          try act >>= \case
            Right a -> pure a
            Left (AppExceptionTree err) -> do
              runInIO (logError (prettyErrorTree err))
              respondOrig (Wai.responseLBS Http.status500 [] "")
            Left (AppExceptionPretty err) -> do
              runInIO (logError (err & Pretty.prettyErrsNoColor & stringToText))
              respondOrig (Wai.responseLBS Http.status500 [] "")
            Left (AppExceptionEnc err) -> do
              runInIO (logError (Enc.encToTextPrettyColored err))
              respondOrig (Wai.responseLBS Http.status500 [] "")

    catchAppException $ do
      let torrentIdMp span =
            parseMultipartOrThrow
              span
              req
              ( do
                  label @"torrentId" <$> Multipart.field "torrent-id" ((Field.utf8 >>> Field.signedDecimal >>> Field.bounded @Int "int"))
              )

      let parseQueryArgsNewSpan spanName parser =
            Parse.runParse "Unable to find the right request query arguments" (lmap Wai.queryString parser) req
              & assertMNewSpan spanName (first AppExceptionTree)

      let handlers :: Handlers (AppT IO)
          handlers =
            Map.fromList $
              ourHtmlIntegrities.handlers
                <> [ ( "",
                       HtmlStream (pure ()) $ \_dat span ->
                         ( pure $ htmlPageChrome ourHtmlIntegrities "whatcd-resolver",
                           do
                             counterHtml <- counterHtmlM
                             mainHtml counterHtml uniqueRunId span
                         )
                     ),
                     ( "redacted-search",
                       HtmlStream (label @"searchstr" <$> singleQueryArgument "searchstr" identity) $
                         \dat _span ->
                           ( pure $ htmlPageChrome ourHtmlIntegrities [fmt|whatcd-resolver – Search – {dat.queryArgs.searchstr & bytesToTextUtf8Lenient}|],
                             do
                               runTransaction $ do
                                 res <- redactedSearchAndInsert (lbl #maxPages 0) [("searchstr", dat.queryArgs.searchstr)]
                                 (table, settings) <-
                                   concurrentlyTraced
                                     ( do
                                         d <-
                                           getBestTorrentsData
                                             bestTorrentsDataDefault
                                             ( Just
                                                 ( E21
                                                     (label @"onlyTheseTorrents" res.newTorrents)
                                                 ) ::
                                                 Maybe
                                                   ( E2
                                                       "onlyTheseTorrents"
                                                       [Label "torrentId" Int]
                                                       "artistRedactedId"
                                                       Int
                                                   )
                                             )
                                         pure $ mkBestTorrentsTableByReleaseType d
                                     )
                                     (getSettings)
                                 pure $
                                   mainHtml'
                                     ( MainHtml
                                         { returnUrl = dat.returnUrl,
                                           counterHtml = "",
                                           mainContent =
                                             [hsx|<h1>Search results for <pre>{dat.queryArgs.searchstr}</pre></h1>{table}|],
                                           uniqueRunId,
                                           searchFieldContent = dat.queryArgs.searchstr & bytesToTextUtf8Lenient,
                                           settings
                                         }
                                     )
                           )
                     ),
                     ( "snips/redacted/torrentDataJson",
                       Html $ \span -> do
                         dat <- torrentIdMp span
                         Html.mkVal <$> (runTransaction $ getTorrentById dat)
                     ),
                     ( "snips/redacted/getTorrentFile",
                       HtmlOrReferer $ \span -> do
                         dat <- torrentIdMp span
                         runTransaction $ do
                           settings <- getSettings
                           result <-
                             redactedGetTorrentFileAndInsert
                               ( t2
                                   #torrentId
                                   dat.torrentId
                                   #freelechTokensExhaustedAt
                                   settings.freelechTokensExhaustedAt
                               )
                           -- Update exhaustion timestamp based on freeleech status
                           case result.freelechStatus of
                             NoTokensRemaining -> do
                               now <- liftIO getCurrentTime
                               _ <-
                                 writeSettings
                                   [ T2
                                       (label @"key" "freelechTokensExhaustedAt")
                                       (label @"val" $ Json.toJSON now)
                                   ]
                               pure ()
                             FreeleechPossible -> do
                               -- Clear exhaustion timestamp if tokens are working
                               when (isJust settings.freelechTokensExhaustedAt) $ do
                                 _ <-
                                   writeSettings
                                     [ T2
                                         (label @"key" "freelechTokensExhaustedAt")
                                         (label @"val" Json.Null)
                                     ]
                                 pure ()
                           running <-
                             lift @Transaction $
                               doTransmissionRequest' (transmissionRequestAddTorrent result)
                           updateTransmissionTorrentHashById
                             ( T2
                                 (getLabel @"torrentHash" running)
                                 (getLabel @"torrentId" dat)
                             )
                           pure $
                             everySecond
                               "snips/transmission/getTorrentState"
                               (Enc.object [("torrent-hash", Enc.text running.torrentHash)])
                               "Starting"
                     ),
                     -- TODO: this is bad duplication??
                     ( "snips/redacted/startTorrentFile",
                       Html $ \span -> do
                         dat <- torrentIdMp span
                         runTransaction $ do
                           file <-
                             getTorrentFileById dat
                               <&> annotate [fmt|No torrent file for torrentId "{dat.torrentId}"|]
                               >>= orAppThrow span

                           running <-
                             lift @Transaction $
                               doTransmissionRequest' (transmissionRequestAddTorrent file)
                           updateTransmissionTorrentHashById
                             ( T2
                                 (getLabel @"torrentHash" running)
                                 (getLabel @"torrentId" dat)
                             )
                           pure $
                             everySecond
                               "snips/transmission/getTorrentState"
                               (Enc.object [("torrent-hash", Enc.text running.torrentHash)])
                               "Starting"
                     ),
                     ( "snips/transmission/getTorrentState",
                       Html $ \span -> do
                         dat <- parseMultipartOrThrow span req $ label @"torrentHash" <$> Multipart.field "torrent-hash" Field.utf8
                         status <-
                           doTransmissionRequest'
                             ( transmissionRequestListOnlyTorrents
                                 ( T2
                                     (label @"ids" [label @"torrentHash" dat.torrentHash])
                                     (label @"fields" ["hashString"])
                                 )
                                 (Json.keyLabel @"torrentHash" "hashString" Json.asText)
                             )
                             <&> List.find (\torrent -> torrent.torrentHash == dat.torrentHash)

                         pure $
                           case status of
                             Nothing -> [hsx|ERROR unknown|]
                             Just _torrent -> [hsx|Running|]
                     ),
                     ( "snips/jsonld/render",
                       do
                         HtmlWithQueryArgs
                           ( label @"target"
                               <$> (singleQueryArgument "target" Field.utf8 >>> textToURI >>> Http.uriToRequestOptionsGet)
                           )
                           ( \dat _span -> do
                               jsonld <- httpGetJsonLd dat.queryArgs.target
                               pure $ renderJsonld jsonld
                           )
                     ),
                     ("counter", counterHandler),
                     ( "populate-recommendations",
                       HtmlOrReferer $ \span -> do
                         runTransaction $ do
                           addEventSimple span "Starting recommendation population"

                           -- First populate similar artists for favorites
                           favoritesResult <- populateSimilarArtistsForFavorites
                           addAttribute span "favorites-processed" (favoritesResult.processedArtists, naturalDecimalT)

                           -- Then populate releases for those similar artists
                           releasesResult <- populateReleasesForSimilarArtists
                           addAttribute span "releases-processed" (releasesResult.processedArtists, naturalDecimalT)

                           addEventSimple span "Recommendation population completed"

                           pure $
                             [hsx|
                               <div>
                                 <h2>Recommendation Population Complete!</h2>
                                 <p>Processed {favoritesResult.processedArtists} favorite artists</p>
                                 <p>Found releases for {releasesResult.processedArtists} similar artists</p>
                                 <p><a href="/">Return to main page</a></p>
                               </div>
                             |]
                     ),
                     ( "artist",
                       do
                         HtmlStream
                           ( label @"artistRedactedId"
                               <$> ( singleQueryArgument
                                       "redacted_id"
                                       parseRedactedId
                                   )
                           )
                           $ \dat _span ->
                             ( do
                                 runTransaction $ do
                                   (artistName, _) <-
                                     concurrentlyTraced
                                       ( inSpan' "finding artist name" $ \span -> do
                                           addAttribute span "artist-redacted-id" (dat.queryArgs.artistRedactedId, intDecimalT)
                                           mArtistName <- getArtistNameById (lbl #artistId dat.queryArgs.artistRedactedId)
                                           let pageTitle = case mArtistName of
                                                 Nothing -> "whatcd-resolver"
                                                 Just a -> [fmt|{a} - Artist Page - whatcd-resolver|]
                                           pure $ htmlPageChrome ourHtmlIntegrities pageTitle
                                       )
                                       ( do
                                           execute [sql|INSERT INTO redacted.artist_favourites (artist_id) VALUES (?) ON CONFLICT DO NOTHING|] (Only (dat.queryArgs.artistRedactedId :: Int))
                                       )
                                   pure artistName,
                               do
                                 artistPage (T2 dat.queryArgs (label @"uniqueRunId" uniqueRunId))
                             )
                     ),
                     ( "artist/refresh",
                       HtmlOrRedirect $
                         \span -> do
                           dat <-
                             parseMultipartOrThrow
                               span
                               req
                               ( label @"artistId"
                                   <$> Multipart.field
                                     "artist-id"
                                     parseRedactedId
                               )
                           runTransaction $ redactedRefreshArtist dat
                           pure $ E22 (label @"redirectTo" $ textToBytesUtf8 $ mkArtistLink dat)
                     ),
                     ( "serve/torrent",
                       HtmlWithQueryArgsRedirect
                         ( do
                             torrentId <- singleQueryArgument "torrent-id" parseRedactedId
                             fileId <- singleQueryArgument "file-id" (Field.utf8 >>> Field.decimalNatural)
                             pure $ t2 #torrentId torrentId #fileId fileId
                         )
                         ( \dat _span -> runTransaction $ do
                             lift getTransmissionDownloads >>= \case
                               Nothing -> do
                                 pure $ e31 #err "Transmission download disabled"
                               Just transmission -> do
                                 mFilePath <- getTorrentFilePath dat.queryArgs
                                 case mFilePath.torrent of
                                   Nothing -> do
                                     pure $ e31 #err "Torrent file not found"
                                   Just filePath -> do
                                     let redirectPath = transmission.staticFileEndpoint <> "/" <> (filePath & stringToText)
                                     pure $ e32 #redirectTo (textToBytesUtf8 redirectPath)
                         )
                     ),
                     ( "serve/torrent/cover",
                       HtmlWithQueryArgsRedirect
                         ( lbl #torrentId <$> singleQueryArgument "torrent-id" parseRedactedId
                         )
                         ( \dat _span -> runTransaction $ do
                             lift getTransmissionDownloads >>= \case
                               Nothing -> do
                                 pure $ e31 #err "Transmission download disabled"
                               Just transmission -> do
                                 mFilePath <- getTorrentCoverArt dat.queryArgs
                                 case mFilePath of
                                   Nothing -> do
                                     pure $ e31 #err "Torrent cover not found"
                                   Just ca -> do
                                     ca
                                       & caseE2
                                         ( t2
                                             #coverArtStatic
                                             ( \filePath -> do
                                                 let redirectPath = transmission.staticFileEndpoint <> "/" <> (filePath & stringToText)
                                                 pure $ e32 #redirectTo (textToBytesUtf8 redirectPath)
                                             )
                                             #coverArtBytes
                                             ( \c -> do
                                                 pure $ e33 #direct (t2 #contentType c.mimeType #bytes c.picture)
                                             )
                                         )
                         )
                     ),
                     ( "autorefresh",
                       Plain $ do
                         qry <-
                           parseQueryArgsNewSpan
                             "Autorefresh Query Parse"
                             ( label @"hasItBeenRestarted"
                                 <$> singleQueryArgument "hasItBeenRestarted" Field.utf8
                             )
                         pure $
                           Wai.responseLBS
                             Http.ok200
                             ( [("Content-Type", "text/html")]
                                 <> if uniqueRunId /= qry.hasItBeenRestarted
                                   then -- cause the client side to refresh
                                     [("HX-Refresh", "true")]
                                   else []
                             )
                             ""
                     )
                   ]
      runInIO $
        runHandlers
          ( Html $ \span -> do
              -- counterHtml <- counterHtmlM
              -- mainHtml counterHtml uniqueRunId span
              appThrow span "Unknown route"
          )
          handlers
          req
          respondOrig
  where
    everySecond :: Text -> Enc -> Html -> Html
    everySecond call extraData innerHtml = [hsx|<div hx-trigger="every 1s" hx-swap="outerHTML" hx-post={call} hx-vals={Enc.encToBytesUtf8 extraData}>{innerHtml}</div>|]

    mainHtml :: Html -> Text -> Otel.Span -> AppT IO Html
    mainHtml counterHtml uniqueRunId _span = runTransaction $ do
      -- jsonld <-
      --   httpGetJsonLd
      --     ( URI.parseURI "https://musicbrainz.org/work/92000fd4-d304-406d-aeb4-6bdbeed318ec" & annotate "not an URI" & unwrapError,
      --       "https://musicbrainz.org/work/92000fd4-d304-406d-aeb4-6bdbeed318ec"
      --     )
      --     <&> renderJsonld
      ((bestTorrentsTable, recommendedTable), settings) <-
        concurrentlyTraced
          ( do
              -- Fetch both latest releases and recommended releases in parallel
              (latestReleases, recommendedReleases) <-
                concurrentlyTraced
                  ( getBestTorrentsData
                      ( BestTorrentsData
                          { limitResults = Just 100,
                            ordering = ByLastReleases,
                            onlyFavourites = True,
                            disallowedReleaseTypes =
                              [ releaseTypeBootleg,
                                releaseTypeGuestAppearance
                              ],
                            ..
                          }
                      )
                      Nothing
                  )
                  ( getRecommendedTorrentsData
                      ( RecommendedTorrentsData
                          { limitResults = Just 50,
                            disallowedReleaseTypes =
                              [ releaseTypeBootleg,
                                releaseTypeGuestAppearance,
                                releaseTypeRemix,
                                releaseTypeDJMix
                              ]
                          }
                      )
                  )
              let latestTable = case latestReleases & nonEmpty of
                    Nothing -> [hsx|<h1>Latest Releases</h1><p>No torrents found</p>|]
                    Just d' -> mkBestTorrentsTableSection (lbl #sectionName "Latest Releases") d'
              let recommendedTableHtml = case recommendedReleases & nonEmpty of
                    Nothing ->
                      [hsx|
                      <h1>Recommended</h1>
                      <p>No recommended releases found</p>
                      <form action="populate-recommendations" method="post">
                        <button type="submit" hx-disabled-elt="this">
                          Fetch New Recommendations
                        </button>
                        <div class="htmx-indicator">Fetching recommendations...</div>
                      </form>
                    |]
                    Just d' -> mkRecommendedTorrentsTableSection (lbl #sectionName "Recommended") d'
              pure (latestTable, recommendedTableHtml)
          )
          (getSettings)
      -- transmissionTorrentsTable <- lift @Transaction getTransmissionTorrentsTable
      pure $
        mainHtml'
          ( MainHtml
              { returnUrl = "/",
                counterHtml,
                mainContent =
                  [hsx|
                  {bestTorrentsTable}
                  {recommendedTable}
                |],
                uniqueRunId,
                settings,
                searchFieldContent = ""
              }
          )

parseRedactedId :: Field.FieldParser' Error ByteString Int
parseRedactedId =
  ( Field.utf8
      >>> (Field.decimalNatural <&> toInteger)
      >>> (Field.bounded @Int "Int")
  )

data MainHtml = MainHtml
  { returnUrl :: ByteString,
    counterHtml :: Html,
    mainContent :: Html,
    searchFieldContent :: Text,
    uniqueRunId :: Text,
    settings :: Settings
  }

mainHtml' :: MainHtml -> Html
mainHtml' dat = do
  let freelechStatus = case dat.settings.freelechTokensExhaustedAt of
        Nothing -> [hsx|<p>Using freeleech tokens (automatic)</p>|]
        Just _timestamp -> [hsx|<p>Not using freeleech tokens</p>|]
  [hsx|
            <!-- {dat.counterHtml} -->
            {freelechStatus}
            {progressPlayer}
            <style>
              progress-player {
                max-width: 400px;
              }
            </style>

            <form action="redacted-search">
              <label for="redacted-search-input">Redacted Search</label>
              <input
                id="redacted-search-input"
                type="text"
                name="searchstr"
                value={dat.searchFieldContent} />
              <button type="submit" hx-disabled-elt="this">Search</button>
              <div class="htmx-indicator">Search running!</div>
            </form>

            <div>
              {dat.mainContent}
            </div>

            <!-- refresh the page if the uniqueRunId is different -->
            <!-- <input
                hidden
                type="text"
                id="autorefresh"
                name="hasItBeenRestarted"
                value={dat.uniqueRunId}
                hx-get="/autorefresh"
                hx-trigger="every 5s"
                hx-swap="none"
            /> -->
            |]
  where
    progressPlayer =
      ( HtmlI.customParent "progress-player"
          Html.! Html.customAttribute "src" "/serve/torrent?torrent-id=4854922&file-id=0"
          Html.! Html.customAttribute "coverart" "/serve/torrent/cover?torrent-id=4854922"
          Html.! Html.customAttribute "artist" "Kendrick Lamar"
          Html.! Html.customAttribute "title" "Not Like Us"
          $ mempty
      )
        <> [hsx|<script src="/static/progress-player.js"></script>|]

parseMultipartOrThrow :: (MonadIO m, MonadThrow m, MonadLogger m) => Otel.Span -> Wai.Request -> Multipart.MultipartParseT m a -> m a
parseMultipartOrThrow span req parser =
  Multipart.parseMultipartOrThrow
    (appThrow span . AppExceptionTree)
    parser
    req

-- | Reload the current page (via the Referer header) if the browser has Javascript disabled (and thus htmx does not work). This should make post requests work out of the box.
htmxOrReferer :: Wai.Request -> Wai.Response -> Wai.Response
htmxOrReferer req resp = do
  let fnd h = req & Wai.requestHeaders & List.find (\(hdr, _) -> hdr == h)
  let referer = fnd "Referer"
  if
    | Just _ <- fnd "Hx-Request" -> resp
    | Nothing <- referer -> resp
    | Just (_, rfr) <- referer -> do
        Wai.responseLBS seeOther303 [("Location", rfr)] ""

-- | Redirect to the given page, if the browser has Javascript enabled use HTMX client side redirect, otherwise use a normal HTTP redirect.
redirectOrFallback :: ByteString -> (Status -> (CI ByteString, ByteString) -> Wai.Response) -> Wai.Request -> Wai.Response
redirectOrFallback target responseFn req = do
  let fnd h = req & Wai.requestHeaders & List.find (\(hdr, _) -> hdr == h)
  case fnd "Hx-Request" of
    Just _ -> responseFn Http.ok200 ("Hx-Redirect", target)
    Nothing -> responseFn Http.seeOther303 ("Location", target)

htmlPageChrome :: OurHtmlIntegrities -> Text -> HtmlHead
htmlPageChrome integrities title =
  HtmlHead
    { title,
      headContent =
        [hsx|
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <!--
          prevent favicon request, based on answers in
          https://stackoverflow.com/questions/1321878/how-to-prevent-favicon-ico-requests
          TODO: create favicon
        -->
        <link rel="icon" href="data:,">
        {integrities.html}
        <style>
          dl {
            margin: 1em;
            padding: 0.5em 1em;
            border: thin solid;
          }
        </style>
    |]
    }

data OurHtmlIntegrities = OurHtmlIntegrities
  { html :: Html,
    handlers :: [(Text, HandlerResponse)]
  }

prefetchHtmlIntegrities :: App OurHtmlIntegrities
prefetchHtmlIntegrities = do
  let resources =
        [ HtmlIntegrity
            { integrityName = "Stylize CSS",
              integrityUrl = "https://raw.githubusercontent.com/vasanthv/stylize.css/master/stylize.css",
              integrityHash = "sha384-EsaVGfq7QMIquv7LCLomD9pQFZbPh2fOY3gcgN9MW/AlV2aQk/miZ1/EbrcwMr67",
              localPath = "resources/stylize.css",
              provideSourceMap = False,
              isTag = e21 #link (),
              ignoreUpstreamContentType = True
            },
          HtmlIntegrity
            { integrityName = "htmx",
              integrityUrl = "https://unpkg.com/htmx.org@1.9.2",
              integrityHash = "sha384-L6OqL9pRWyyFU3+/bjdSri+iIphTN/bvYyM37tICVyOJkWZLpP2vGn6VUEXgzg6h",
              localPath = "resources/htmx.js",
              provideSourceMap = False,
              isTag = e22 #script (),
              ignoreUpstreamContentType = False
            },
          HtmlIntegrity
            { integrityName = "howler.js",
              integrityUrl = "https://unpkg.com/howler@2.2.4",
              integrityHash = "sha384-zh7VMq7y7iAkd4M6bmTa47ENw1qFIjBlwRMNxITqgclnztSAK/ANjxkhRtSoIxFG",
              localPath = "resources/howler.js",
              provideSourceMap = True,
              isTag = e22 #script (),
              ignoreUpstreamContentType = False
            }
        ]
  resources
    & mapConcurrentlyTraced
      ( \r ->
          prefetchResourceIntegrity r <&> \(html, handler) ->
            ( html,
              [(r.localPath, handler (Arg @"giveSourceMap" False))]
                -- a little hacky, we provide an extra handler if there is a source map
                <> ifTrue
                  (r.provideSourceMap)
                  [(r.localPath <> ".map", handler (Arg @"giveSourceMap" True))]
            )
      )
    <&> fold
    <&> \(html, handlers) -> OurHtmlIntegrities {..}

artistPage ::
  ( HasField "artistRedactedId" dat Int,
    HasField "uniqueRunId" dat Text
  ) =>
  dat ->
  App Html
artistPage dat = runTransaction $ do
  (fresh, settings) <-
    concurrentlyTraced
      ( getBestTorrentsData
          bestTorrentsDataDefault
          (Just $ E22 (getLabel @"artistRedactedId" dat))
      )
      (getSettings)
  let torrents = mkBestTorrentsTableByReleaseType fresh

  let returnUrl =
        textToBytesUtf8 $
          mkArtistLink (label @"artistId" (dat.artistRedactedId))

  let mainContent =
        [hsx|
        <div id="artist-torrents">
          {torrents}
        </div>

        <form method="post" action="artist/refresh" hx-post="artist/refresh">
          <input
            hidden
            type="text"
            name="artist-id"
            value={dat.artistRedactedId & buildText intDecimalT}
            />
          <button type="submit" hx-disabled-elt="this">Refresh Artist Page</button>
          <div class="htmx-indicator">Refreshing!</div>
        </form>
      |]
  pure $
    mainHtml'
      ( MainHtml
          { -- pageTitle,
            returnUrl,
            counterHtml = "",
            mainContent,
            uniqueRunId = dat.uniqueRunId,
            searchFieldContent = "",
            settings
          }
      )

type Handlers m = Map Text HandlerResponse

data QueryArgsDat a = QueryArgsDat
  { queryArgs :: a,
    returnUrl :: ByteString
  }

data HtmlHead = HtmlHead
  { title :: Text,
    headContent :: Html
  }

data HandlerResponse where
  -- | render html
  Html :: (Otel.Span -> App Html) -> HandlerResponse
  -- | either render html or redirect to another page
  HtmlOrRedirect :: (Otel.Span -> App (E2 "respond" Html "redirectTo" ByteString)) -> HandlerResponse
  -- | render html after parsing some query arguments
  HtmlWithQueryArgs :: Parse Query a -> (QueryArgsDat a -> Otel.Span -> App Html) -> HandlerResponse
  -- | Redirect (HTTP 302) to the given path or show 404 with error message
  HtmlWithQueryArgsRedirect ::
    Parse Query a ->
    ( QueryArgsDat a ->
      Otel.Span ->
      App
        ( E3
            "err"
            Error
            "redirectTo"
            ByteString
            "direct"
            (T2 "contentType" Text "bytes" ByteString)
        )
    ) ->
    HandlerResponse
  -- | render html or reload the page via the Referer header if no htmx
  HtmlOrReferer :: (Otel.Span -> App Html) -> HandlerResponse
  -- | render html and stream the head before even doing any work in the handler
  HtmlStream :: Parse Query a -> (QueryArgsDat a -> Otel.Span -> (App HtmlHead, App Html)) -> HandlerResponse
  -- | parse the request as POST submission, then redirect to the given endpoint
  PostAndRedirect ::
    forall dat.
    App (MultipartParseT (AppT IO) dat) ->
    (Otel.Span -> dat -> App (Label "redirectTo" ByteString)) ->
    HandlerResponse
  -- | render a plain wai response
  Plain :: App Wai.Response -> HandlerResponse

runHandlers ::
  HandlerResponse ->
  (Map Text HandlerResponse) ->
  Wai.Request ->
  (Wai.Response -> IO ResponseReceived) ->
  App ResponseReceived
runHandlers defaultHandler handlers req respond = withRunInIO $ \runInIO -> do
  let path = req & Wai.pathInfo & Text.intercalate "/"
  let inRouteSpan =
        Otel.inSpan'
          [fmt|Route /{path}|]
          ( Otel.defaultSpanArguments
              { Otel.attributes =
                  HashMap.fromList
                    [ ("_.server.path", Otel.toAttribute @Text path),
                      ("_.server.query_args", Otel.toAttribute @Text (req.rawQueryString & bytesToTextUtf8Lenient))
                    ]
              }
          )
  let html' resp act =
        inRouteSpan
          ( \span -> do
              res <- act span <&> (\h -> label @"html" h)
              addEventSimple span "Got Html result, rendering…"
              liftIO $ respond (resp res)
          )
  let htmlResp res = Wai.responseLBS Http.ok200 ([("Content-Type", "text/html")]) . Html.renderHtml $ res.html
  let html = html' htmlResp
  let htmlOrReferer = html' $ \res -> htmxOrReferer req (htmlResp res)
  let htmlOrRedirect :: (Otel.Span -> App (E2 "respond" Html "redirectTo" ByteString)) -> App ResponseReceived
      htmlOrRedirect = html' $ \res -> case res.html of
        E21 h -> htmlResp (label @"html" h.respond)
        E22 r ->
          redirectOrFallback
            r.redirectTo
            (\status header -> Wai.responseLBS status [header] "")
            req
  let redirectOr404 ::
        ( Otel.Span ->
          App
            ( E3
                "err"
                Error
                "redirectTo"
                ByteString
                "direct"
                (T2 "contentType" Text "bytes" ByteString)
            )
        ) ->
        App ResponseReceived

      redirectOr404 = html' $ \res ->
        res.html
          & caseE3
            ( t3
                #err
                ( \err -> do
                    Wai.responseLBS Http.notFound404 [("Content-Type", "text/plain")] (err & prettyError & textToBytesUtf8 & toLazyBytes)
                )
                #redirectTo
                (\r -> Wai.responseLBS Http.seeOther303 [("Location", r)] "")
                #direct
                ( \direct -> do
                    Wai.responseLBS
                      Http.ok200
                      [("Content-Type", direct.contentType & textToBytesUtf8)]
                      (toLazyBytes direct.bytes)
                )
            )

  let postAndRedirect ::
        MultipartParseT (AppT IO) dat ->
        (Otel.Span -> dat -> App (Label "redirectTo" ByteString)) ->
        App ResponseReceived
      postAndRedirect parser act = inRouteSpan $ \span -> do
        if (req & Wai.requestMethod) == "POST"
          then do
            dat <- parseMultipartOrThrow span req parser
            res <- act span dat
            liftIO $ respond (Wai.responseLBS Http.seeOther303 [("Location", res.redirectTo)] "")
          else do
            liftIO $ respond (Wai.responseLBS Http.methodNotAllowed405 [] "")
  let htmlWithQueryArgs' parser =
        case req & Parse.runParse "Unable to find the right request query arguments" (lmap Wai.queryString parser) of
          Right queryArgs -> Right $ QueryArgsDat {queryArgs, returnUrl = (req & Wai.rawPathInfo) <> (req & Wai.rawQueryString)}
          Left err ->
            Left
              ( \span -> do
                  recordException
                    span
                    ( T2
                        (label @"type_" "Query Parse Exception")
                        (label @"message" (prettyErrorTree err))
                    )

                  pure
                    [hsx|
                              <h1>Error:</h1>
                              <pre>{err & prettyErrorTree}</pre>
                            |]
              )
  let htmlWithQueryArgs parser act = case htmlWithQueryArgs' parser of
        Right dat -> html (act dat)
        Left act' -> html act'

  let htmlWithQueryArgsRedirect parser act = case htmlWithQueryArgs' parser of
        Right dat -> redirectOr404 (act dat)
        Left act' -> html act'

  let htmlStream :: Parse Query a -> (QueryArgsDat a -> Otel.Span -> (App HtmlHead, App Html)) -> App ResponseReceived
      htmlStream parser act = inRouteSpan $ \span -> do
        case htmlWithQueryArgs' parser of
          Left act' -> html act'
          Right dat -> do
            let (mkHead, mkBody) = act dat span
            -- start the body work (heh) immediately, but stream the head first
            withAsyncTraced mkBody $ \bodyAsync -> do
              withRunInIO $ \runInIO' -> respond $ Wai.responseStream Http.ok200 [("Content-Type", "text/html")] $ \send flush -> do
                runInIO' $ inSpan "sending <head>" $ do
                  htmlHead <- mkHead
                  liftIO $ do
                    send "<!DOCTYPE html>\n"
                    send "<html>\n"
                    send $
                      Html.renderHtmlBuilder $
                        [hsx|
                            <head>
                              <title>{htmlHead.title}</title>
                              {htmlHead.headContent}
                            </head>
                        |]
                    flush
                htmlBody <- liftIO $ wait bodyAsync
                send "<body>\n"
                send $ Html.renderHtmlBuilder htmlBody
                send "</body>\n"
                send "</html>\n"
                flush

  let handler =
        handlers
          & Map.lookup path
          & fromMaybe defaultHandler
          & \case
            Html act -> html act
            HtmlOrRedirect act -> htmlOrRedirect act
            HtmlWithQueryArgs parser act -> htmlWithQueryArgs parser act
            HtmlWithQueryArgsRedirect parser act -> htmlWithQueryArgsRedirect parser act
            HtmlOrReferer act -> htmlOrReferer act
            HtmlStream parser act -> htmlStream parser act
            PostAndRedirect mParser act -> mParser >>= \parser -> postAndRedirect parser act
            Plain act -> liftIO $ runInIO act >>= respond
  runInIO handler

singleQueryArgument :: Text -> FieldParser ByteString to -> Parse Http.Query to
singleQueryArgument field inner =
  Parse.mkParsePushContext
    field
    ( \qry -> case qry
        & mapMaybe
          ( \(k, v) ->
              if k == (field & textToBytesUtf8)
                then Just v
                else Nothing
          ) of
        [] -> Left [fmt|No such query argument "{field}"|]
        [Nothing] -> Left [fmt|Expected one query argument with a value, but "{field}" was a query flag|]
        [Just one] -> Right one
        more -> Left [fmt|More than one value for query argument "{field}": {show more}|]
    )
    >>> Parse.fieldParser inner

singleQueryArgumentMay :: Text -> FieldParser ByteString to -> Parse Http.Query (Maybe to)
singleQueryArgumentMay field inner =
  Parse.mkParsePushContext
    field
    ( \qry -> case qry
        & mapMaybe
          ( \(k, v) ->
              if k == (field & textToBytesUtf8)
                then Just v
                else Nothing
          ) of
        [] -> Right Nothing
        [Nothing] -> Left [fmt|Expected one query argument with a value, but "{field}" was a query flag|]
        [Just one] -> Right (Just one)
        more -> Left [fmt|More than one value for query argument "{field}": {show more}|]
    )
    >>> Parse.maybe (Parse.fieldParser inner)

data ArtistFilter = ArtistFilter
  { onlyArtist :: Maybe (Label "artistId" Text)
  }

doIfJust :: (Applicative f) => (a -> f ()) -> Maybe a -> f ()
doIfJust = traverse_

data RecommendedTorrentsData = RecommendedTorrentsData
  { limitResults :: Maybe Natural,
    disallowedReleaseTypes :: [ReleaseType]
  }

recommendedTorrentsDataDefault :: RecommendedTorrentsData
recommendedTorrentsDataDefault =
  RecommendedTorrentsData
    { limitResults = Nothing,
      disallowedReleaseTypes = []
    }

data BestTorrentsData = BestTorrentsData
  { limitResults :: Maybe Natural,
    ordering :: BestTorrentsOrdering,
    disallowedReleaseTypes :: [ReleaseType],
    onlyFavourites :: Bool
  }

bestTorrentsDataDefault :: BestTorrentsData
bestTorrentsDataDefault =
  BestTorrentsData
    { limitResults = Nothing,
      ordering = BySeedingWeight,
      disallowedReleaseTypes = [],
      onlyFavourites = False
    }

-- | Get recommended torrents from similar artists (not already in favorites)
getRecommendedTorrentsData ::
  RecommendedTorrentsData ->
  AppTransaction [T2 "torrentData" (TorrentData (Label "percentDone" Percentage)) "recommendedBy" [T3 "favoritedArtistId" Int "favoritedArtistName" Text "recommendedArtistId" Int]]
getRecommendedTorrentsData opts = inSpan' "get recommended torrents data" $ \span -> do
  -- Get recommendations directly from SQL with all mappings included
  recommendationsWithoutPercentage <-
    getBestRecommendations
      ( t2
          #disallowedReleaseTypes
          opts.disallowedReleaseTypes
          #limitResults
          opts.limitResults
      )

  case recommendationsWithoutPercentage of
    [] -> do
      addAttribute span "recommendations.count" (0 :: Int, intDecimalT)
      pure []
    recommendations -> do
      addAttribute span "recommendations.count" (List.length recommendations, intDecimalT)

      -- Apply transmission status updates like in getBestTorrentsData
      let torrentsForStatus = recommendations <&> (.torrentData)
      (statusInfo, transmissionStatus) <-
        getAndUpdateTransmissionTorrentsStatus
          ( torrentsForStatus
              & mapMaybe
                ( \td -> case td.torrentStatus of
                    InTransmission h -> Just (getLabel @"torrentHash" h, td)
                    _ -> Nothing
                )
              & Map.fromList
          )

      updatedRecommendations <-
        if statusInfo.knownTorrentsStale
          then inSpan' "Fetch recommended torrents again" $ \span' -> do
            addEventSimple span' "The transmission torrent list was out of date, refetching torrent list."
            getBestRecommendations
              ( t2
                  #disallowedReleaseTypes
                  opts.disallowedReleaseTypes
                  #limitResults
                  opts.limitResults
              )
          else pure recommendations

      pure $
        updatedRecommendations
          <&> ( \rec ->
                  let td = rec.torrentData
                      updatedTd = case td.torrentStatus of
                        InTransmission info ->
                          case transmissionStatus & Map.lookup (getLabel @"torrentHash" info) of
                            Nothing -> td {torrentStatus = NotInTransmissionYet}
                            Just transmissionInfo -> td {torrentStatus = InTransmission (T2 (getLabel @"torrentHash" info) (label @"transmissionInfo" transmissionInfo))}
                        NotInTransmissionYet -> td {torrentStatus = NotInTransmissionYet}
                        NoTorrentFileYet -> td {torrentStatus = NoTorrentFileYet}
                   in T2
                        (label @"torrentData" updatedTd)
                        (label @"recommendedBy" rec.recommendedBy)
              )

getBestTorrentsData ::
  BestTorrentsData ->
  Maybe (E2 "onlyTheseTorrents" [Label "torrentId" Int] "artistRedactedId" Int) ->
  AppTransaction [TorrentData (Label "percentDone" Percentage)]
getBestTorrentsData opts filters = inSpan' "get torrents table data" $ \span -> do
  let onlyArtist = label @"artistRedactedId" <$> (filters >>= getE22 @"artistRedactedId")
  onlyArtist & doIfJust (\a -> addAttribute span "artist-filter.redacted-id" (a.artistRedactedId, intDecimalT))
  let onlyTheseTorrents = filters >>= getE21 @"onlyTheseTorrents"
  onlyTheseTorrents & doIfJust (\a -> addAttribute span "torrent-filter.ids" (a <&> (getLabel @"torrentId") & showToText & Otel.toAttribute))
  let limitResults = getField @"limitResults" opts

  let ordering = opts.ordering
  let disallowedReleaseTypes = opts.disallowedReleaseTypes
  let onlyFavourites = opts.onlyFavourites
  let getBest = getBestTorrents GetBestTorrentsFilter {..}

  bestStale :: [TorrentData ()] <- getBest
  (statusInfo, transmissionStatus) <-
    getAndUpdateTransmissionTorrentsStatus
      ( bestStale
          & mapMaybe
            ( \td -> case td.torrentStatus of
                InTransmission h -> Just (getLabel @"torrentHash" h, td)
                _ -> Nothing
            )
          & Map.fromList
      )
  bestBest <-
    -- Instead of serving a stale table when a torrent gets deleted, fetch
    -- the whole view again. This is a little wasteful, but torrents
    -- shouldn’t get deleted very often, so it’s fine.
    -- Re-evaluate invariant if this happens too often.
    if statusInfo.knownTorrentsStale
      then inSpan' "Fetch torrents table data again" $
        \span' -> do
          addEventSimple span' "The transmission torrent list was out of date, refetching torrent list."
          getBest
      else pure bestStale
  pure $
    bestBest
      -- filter out some kinds we don’t really care about
      & filter
        ( \td ->
            td.releaseType
              `List.notElem` [ releaseTypeCompilation,
                               releaseTypeDJMix,
                               releaseTypeMixtape,
                               releaseTypeRemix
                             ]
        )
      --  we have to update the status of every torrent that’s not in tranmission anymore
      -- TODO I feel like it’s easier (& more correct?) to just do the database request again …
      <&> ( \td -> case td.torrentStatus of
              InTransmission info ->
                case transmissionStatus & Map.lookup (getLabel @"torrentHash" info) of
                  -- TODO this is also pretty dumb, cause it assumes that we have the torrent file if it was in transmission before,
                  -- which is an internal factum that is established in getBestTorrents (and might change later)
                  Nothing -> td {torrentStatus = NotInTransmissionYet}
                  Just transmissionInfo -> td {torrentStatus = InTransmission (T2 (getLabel @"torrentHash" info) (label @"transmissionInfo" transmissionInfo))}
              NotInTransmissionYet -> td {torrentStatus = NotInTransmissionYet}
              NoTorrentFileYet -> td {torrentStatus = NoTorrentFileYet}
          )

mkBestTorrentsTableByReleaseType ::
  [TorrentData (Label "percentDone" Percentage)] ->
  Html
mkBestTorrentsTableByReleaseType fresh =
  fresh
    & toList
    & groupAllWithComparison ((.releaseType) >$< releaseTypeComparison)
    & foldMap
      ( \ts -> do
          let releaseType = ts & NonEmpty.head & (.releaseType.stringKey)
          mkBestTorrentsTableSection (lbl #sectionName [fmt|{releaseType}s|]) ts
      )

mkBestTorrentsTableSection ::
  (HasField "sectionName" opts Text) =>
  opts ->
  NonEmpty (TorrentData (Label "percentDone" Percentage)) ->
  Html
mkBestTorrentsTableSection opts torrents = do
  let localTorrent b = case b.torrentStatus of
        NoTorrentFileYet ->
          [hsx|
        <form method="post">
          <input type="hidden" name="torrent-id" value={b.torrentId & show} />
          <button
            formaction="snips/redacted/getTorrentFile"
            hx-post="snips/redacted/getTorrentFile"
            hx-swap="outerHTML"
            hx-vals={Enc.encToBytesUtf8 $ Enc.object [("torrent-id", Enc.int b.torrentId)]}>Upload Torrent</button>
        </form>
        |]
        InTransmission info -> [hsx|{info.transmissionInfo.percentDone.unPercentage}% done|]
        NotInTransmissionYet -> [hsx|<button hx-post="snips/redacted/startTorrentFile" hx-swap="outerHTML" hx-vals={Enc.encToBytesUtf8 $ Enc.object [("torrent-id", Enc.int b.torrentId)]}>Start Torrent</button>|]
  let bestRows :: NonEmpty (TorrentData (Label "percentDone" Percentage)) -> Html
      bestRows rowData =
        rowData
          & foldMap
            ( \b -> do
                let torrentPosition :: Text = [fmt|torrent-{b.torrentId}|]
                let artists =
                      b.artists
                        <&> ( \a ->
                                T2
                                  (label @"url" $ mkArtistLink a)
                                  (label @"content" $ Html.toHtml @Text a.artistName)
                            )
                        & mkLinkList
                let releaseTypeTooltip rt = [fmt|{rt.stringKey} (Release type ID: {rt.intKey})|] :: Text
                [hsx|
                  <tr id={torrentPosition}>
                  <td>{localTorrent b}</td>
                  <td>{Html.toHtml @Int b.groupId}</td>
                  <td>
                    {artists}
                  </td>
                  <td>
                    <a href={mkRedactedTorrentLink (Arg b.groupId)} target="_blank">
                      {Html.toHtml @Text b.torrentGroupJson.groupName}
                    </a>
                  </td>
                  <td title={releaseTypeTooltip b.releaseType}>{Html.toHtml @Text b.releaseType.stringKey}</td>
                  <td>{Html.toHtml @Natural b.torrentGroupJson.groupYear}</td>
                  <td>{Html.toHtml @Int b.seedingWeight}</td>
                  <td>{Html.toHtml @Text b.torrentFormat}</td>
                  <td><details hx-trigger="toggle once" hx-post="snips/redacted/torrentDataJson" hx-vals={Enc.encToBytesUtf8 $ Enc.object [("torrent-id", Enc.int b.torrentId)]}></details></td>
                  </tr>
                |]
            )

  [hsx|
        <h2>{opts.sectionName}</h2>
        <table class="table">
          <thead>
            <tr>
              <th>Local</th>
              <th>Group ID</th>
              <th>Artist</th>
              <th>Name</th>
              <th>Type</th>
              <th>Year</th>
              <th>Weight</th>
              <th>Format</th>
              <th>Torrent</th>
            </tr>
          </thead>
          <tbody>
            {bestRows torrents}
          </tbody>
        </table>
      |]

mkRecommendedTorrentsTableSection ::
  (HasField "sectionName" opts Text) =>
  opts ->
  NonEmpty (T2 "torrentData" (TorrentData (Label "percentDone" Percentage)) "recommendedBy" [T3 "favoritedArtistId" Int "favoritedArtistName" Text "recommendedArtistId" Int]) ->
  Html
mkRecommendedTorrentsTableSection opts recommendedTorrents = do
  let localTorrent b = case b.torrentStatus of
        NoTorrentFileYet ->
          [hsx|
        <form method="post">
          <input type="hidden" name="torrent-id" value={b.torrentId & show} />
          <button
            formaction="snips/redacted/getTorrentFile"
            hx-post="snips/redacted/getTorrentFile"
            hx-swap="outerHTML"
            hx-vals={Enc.encToBytesUtf8 $ Enc.object [("torrent-id", Enc.int b.torrentId)]}>Upload Torrent</button>
        </form>
        |]
        InTransmission info -> [hsx|{info.transmissionInfo.percentDone.unPercentage}% done|]
        NotInTransmissionYet -> [hsx|<button hx-post="snips/redacted/startTorrentFile" hx-swap="outerHTML" hx-vals={Enc.encToBytesUtf8 $ Enc.object [("torrent-id", Enc.int b.torrentId)]}>Start Torrent</button>|]
  let recommendedRows :: NonEmpty (T2 "torrentData" (TorrentData (Label "percentDone" Percentage)) "recommendedBy" [T3 "favoritedArtistId" Int "favoritedArtistName" Text "recommendedArtistId" Int]) -> Html
      recommendedRows rowData =
        rowData
          & foldMap
            ( \rec -> do
                let b = rec.torrentData
                let reasons = rec.recommendedBy
                let torrentPosition :: Text = [fmt|torrent-{b.torrentId}|]
                let recommendedArtistIds = reasons <&> (.recommendedArtistId) & Set.fromList
                let artists =
                      b.artists
                        <&> ( \a ->
                                let isRecommended = a.artistId `Set.member` recommendedArtistIds
                                    content =
                                      if isRecommended
                                        then [hsx|<em>{Html.toHtml @Text a.artistName}</em>|]
                                        else Html.toHtml @Text a.artistName
                                 in T2
                                      (label @"url" $ mkArtistLink a)
                                      (label @"content" content)
                            )
                        & mkLinkList
                let releaseTypeTooltip rt = [fmt|{rt.stringKey} (Release type ID: {rt.intKey})|] :: Text
                let reasonLinks =
                      reasons
                        <&> ( \reason ->
                                T2
                                  (label @"url" $ mkArtistLink (T2 (label @"artistId" reason.favoritedArtistId) (label @"artistName" reason.favoritedArtistName)))
                                  (label @"content" $ Html.toHtml @Text reason.favoritedArtistName)
                            )
                        & mkLinkList
                [hsx|
                  <tr id={torrentPosition}>
                  <td>{localTorrent b}</td>
                  <td>{Html.toHtml @Int b.groupId}</td>
                  <td>
                    {reasonLinks}
                  </td>
                  <td>
                    {artists}
                  </td>
                  <td>
                    <a href={mkRedactedTorrentLink (Arg b.groupId)} target="_blank">
                      {Html.toHtml @Text b.torrentGroupJson.groupName}
                    </a>
                  </td>
                  <td title={releaseTypeTooltip b.releaseType}>{Html.toHtml @Text b.releaseType.stringKey}</td>
                  <td>{Html.toHtml @Natural b.torrentGroupJson.groupYear}</td>
                  <td>{Html.toHtml @Int b.seedingWeight}</td>
                  <td>{Html.toHtml @Text b.torrentFormat}</td>

                  <td><details hx-trigger="toggle once" hx-post="snips/redacted/torrentDataJson" hx-vals={Enc.encToBytesUtf8 $ Enc.object [("torrent-id", Enc.int b.torrentId)]}></details></td>
                  </tr>
                |]
            )

  [hsx|
        <h2>{opts.sectionName}</h2>
        <form action="populate-recommendations" method="post" style="margin-bottom: 1em;">
          <button type="submit" hx-disabled-elt="this">
            Fetch New Recommendations
          </button>
          <div class="htmx-indicator">Fetching recommendations...</div>
        </form>
        <table class="table">
          <thead>
            <tr>
              <th>Local</th>
              <th>Group ID</th>
              <th>Reason</th>
              <th>Artist</th>
              <th>Name</th>
              <th>Type</th>
              <th>Year</th>
              <th>Weight</th>
              <th>Format</th>
              <th>Torrent</th>
            </tr>
          </thead>
          <tbody>
            {recommendedRows recommendedTorrents}
          </tbody>
        </table>
      |]

mkLinkList :: [T2 "url" Text "content" Html] -> Html
mkLinkList xs =
  xs
    <&> ( \x -> do
            [hsx|<a href={x.url}>{x.content}</a>|]
        )
    & List.intersperse ", "
    & mconcat

mkArtistLink :: (HasField "artistId" r Int) => r -> Text
mkArtistLink a = [fmt|/artist?redacted_id={a.artistId}|]

getTransmissionTorrentsTable ::
  App Html
getTransmissionTorrentsTable = do
  let fields =
        [ "hashString",
          "name",
          "percentDone",
          "percentComplete",
          "downloadDir",
          "files"
        ]
  doTransmissionRequest'
    ( transmissionRequestListAllTorrents fields $ do
        Json.asObject <&> KeyMap.toMapText
    )
    <&> \resp ->
      Html.toTable
        ( resp
            & List.sortOn (\m -> m & Map.lookup "percentDone" & fromMaybe (Json.Number 0))
            <&> Map.toList
            -- TODO
            & List.take 100
        )

unzip3PGArray :: [(a1, a2, a3)] -> (PGArray a1, PGArray a2, PGArray a3)
unzip3PGArray xs = xs & unzip3 & \(a, b, c) -> (PGArray a, PGArray b, PGArray c)

assertOneUpdated ::
  (HasField "numberOfRowsAffected" r Natural) =>
  Otel.Span ->
  Text ->
  r ->
  App ()
assertOneUpdated span name x = case x.numberOfRowsAffected of
  1 -> pure ()
  n -> appThrow span ([fmt|{name :: Text}: Expected to update exactly one row, but updated {n :: Natural} row(s)|])

migrate ::
  AppTransaction (Label "numberOfRowsAffected" Natural)
migrate = inSpan "Database Migration" $ do
  execute
    [sql|
    CREATE SCHEMA IF NOT EXISTS redacted;

    CREATE TABLE IF NOT EXISTS redacted.settings (
      id SERIAL PRIMARY KEY,
      key TEXT NOT NULL UNIQUE,
      value JSONB
    );

    CREATE TABLE IF NOT EXISTS redacted.torrent_groups (
      id SERIAL PRIMARY KEY,
      group_id INTEGER,
      group_name TEXT,
      full_json_result JSONB,
      UNIQUE(group_id)
    );

    CREATE TABLE IF NOT EXISTS redacted.torrents_json (
      id SERIAL PRIMARY KEY,
      torrent_id INTEGER,
      torrent_group SERIAL NOT NULL REFERENCES redacted.torrent_groups(id) ON DELETE CASCADE,
      full_json_result JSONB,
      UNIQUE(torrent_id)
    );

    CREATE INDEX IF NOT EXISTS redacted_torrents_json_torrent_group_fk ON redacted.torrents_json (torrent_group);


    ALTER TABLE redacted.torrents_json
    ADD COLUMN IF NOT EXISTS torrent_file bytea NULL;
    ALTER TABLE redacted.torrents_json
    ADD COLUMN IF NOT EXISTS transmission_torrent_hash text NULL;

    -- the seeding weight is used to find the best torrent in a group.
    CREATE OR REPLACE FUNCTION calc_seeding_weight(full_json_result jsonb) RETURNS int AS $$
    BEGIN
      RETURN
        -- three times seeders plus one times snatches
        (3 * (full_json_result->'seeders')::integer
        + (full_json_result->'snatches')::integer
        )
        -- prefer remasters by multiplying them with 3
        * (CASE
            WHEN full_json_result->>'remasterTitle' ILIKE '%remaster%'
            THEN 3
            ELSE 1
          END)
        -- slightly push mp3 V0, to make sure it’s preferred over 320 CBR
        * (CASE
            WHEN full_json_result->>'encoding' ILIKE '%v0%'
            THEN 2
            ELSE 1
          END)
        -- remove 24bit torrents from the result (wayyy too big)
        * (CASE
            WHEN full_json_result->>'encoding' ILIKE '%24bit%'
            THEN 0
            ELSE 1
          END)
        -- discount FLACS, so we only use them when there’s no mp3 alternative (to save space)
        / (CASE
            WHEN full_json_result->>'encoding' ILIKE '%lossless%'
            THEN 5
            ELSE 1
          END)
        ;
    END;
    $$ LANGUAGE plpgsql IMMUTABLE;

    ALTER TABLE redacted.torrents_json
    ADD COLUMN IF NOT EXISTS seeding_weight int NOT NULL GENERATED ALWAYS AS (calc_seeding_weight(full_json_result)) STORED;

    CREATE OR REPLACE FUNCTION artist_record_to_id(artists jsonb) RETURNS int[]
    as $$
      SELECT array_agg(x::int) from jsonb_path_query(artists, '$[*].id') j(x);
    $$ LANGUAGE sql IMMUTABLE;

    ALTER TABLE redacted.torrents_json
    ADD COLUMN IF NOT EXISTS artist_ids int[] NOT NULL GENERATED ALWAYS AS (COALESCE(artist_record_to_id(full_json_result->'artists'), ARRAY[]::int[])) STORED;
    ALTER TABLE redacted.torrent_groups
    ADD COLUMN IF NOT EXISTS artist_ids int[] NOT NULL GENERATED ALWAYS AS (COALESCE(artist_record_to_id(full_json_result->'artists'), ARRAY[]::int[])) STORED;

    CREATE INDEX IF NOT EXISTS torrents_json_artist_ids ON redacted.torrents_json USING GIN (artist_ids);
    CREATE INDEX IF NOT EXISTS torrent_groups_artist_ids ON redacted.torrent_groups USING GIN (artist_ids);

    -- inflect out values of the full json
    CREATE OR REPLACE VIEW redacted.torrents AS
    SELECT
      t.id,
      t.torrent_id,
      t.torrent_group,
      -- the seeding weight is used to find the best torrent in a group.
      t.seeding_weight,
      t.full_json_result,
      t.torrent_file,
      t.transmission_torrent_hash,
      t.artist_ids
    FROM redacted.torrents_json t;

    CREATE INDEX IF NOT EXISTS torrents_json_seeding ON redacted.torrents_json(((full_json_result->'seeding')::integer));
    CREATE INDEX IF NOT EXISTS torrents_json_snatches ON redacted.torrents_json(((full_json_result->'snatches')::integer));

    CREATE TABLE IF NOT EXISTS redacted.artist_favourites (
      id SERIAL PRIMARY KEY,
      artist_id INTEGER NOT NULL,
      UNIQUE(artist_id)
    );

    -- table for storing related/similar artists from the API
    CREATE TABLE IF NOT EXISTS redacted.similar_artists (
      id SERIAL PRIMARY KEY,
      artist_id INTEGER NOT NULL,
      similar_artist_id INTEGER NOT NULL,
      similar_artist_name TEXT NOT NULL,
      score INTEGER NOT NULL,
      created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
      UNIQUE(artist_id, similar_artist_id)
    );

    CREATE INDEX IF NOT EXISTS similar_artists_artist_id_idx ON redacted.similar_artists (artist_id);
    CREATE INDEX IF NOT EXISTS similar_artists_similar_artist_id_idx ON redacted.similar_artists (similar_artist_id);

    -- fast lookup table for artist id -> name mapping
    CREATE TABLE IF NOT EXISTS redacted.artists (
      artist_id INTEGER PRIMARY KEY,
      artist_name TEXT NOT NULL,
      updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
    );

    -- Note: The slow artist_names view has been replaced by the fast redacted.artists table

  |]
    ()

runAppWith :: AppT IO a -> IO (Either TmpPg.StartError a)
runAppWith appT = withTracer $ \tracer -> withDb $ \db -> do
  tool <-
    readTools
      (label @"toolsEnvVar" "WHATCD_RESOLVER_TOOLS")
      ( do
          pgFormat <- readTool "pg_format"
          exiftool <- readTool "exiftool"
          pure $ t2 #pgFormat pgFormat #exiftool exiftool
      )
  prettyPrintDatabaseQueries <-
    Env.lookupEnv "WHATCD_RESOLVER_PRETTY_PRINT_DATABASE_QUERIES" >>= \case
      Nothing -> pure DontPrettyPrintDatabaseQueries
      Just _ -> do
        pgFormat <- initPgFormatPool (label @"pgFormat" tool.pgFormat)
        pure $ PrettyPrintDatabaseQueries pgFormat
  let pgConfig =
        T2
          (label @"logDatabaseQueries" LogDatabaseQueries)
          (label @"prettyPrintDatabaseQueries" prettyPrintDatabaseQueries)
  pgConnPool <-
    Pool.newPool $
      Pool.defaultPoolConfig
        {- resource init action -} ( OtelCore.inSpan
                                       tracer
                                       "Postgres: Create Connection"
                                       Otel.defaultSpanArguments
                                       (Postgres.connectPostgreSQL (db & TmpPg.toConnectionString))
                                   )
        {- resource destruction -} ( \conn ->
                                       OtelCore.inSpan
                                         tracer
                                         "Postgres: Destroy Connection"
                                         Otel.defaultSpanArguments
                                         (Postgres.close conn)
                                   )
        {- unusedResourceOpenTime -} 600
        {- max resources across all stripes -} 20
  transmissionSessionId <- newIORef Nothing
  redactedApiKey <-
    Env.lookupEnv "WHATCD_RESOLVER_REDACTED_API_KEY" >>= \case
      Just k -> pure (k & stringToBytesUtf8)
      Nothing -> runStderrLoggingT $ do
        logInfo "WHATCD_RESOLVER_REDACTED_API_KEY was not set, trying pass"
        runCommandExpect0 "pass" ["internet/redacted/api-keys/whatcd-resolver"]
  transmissionDownloadDirectory <- do
    mPath <- Env.lookupEnv "WHATCD_RESOLVER_TRANSMISSION_DOWNLOAD_DIRECTORY"
    case mPath of
      Nothing -> pure $ Left [fmt|WHATCD_RESOLVER_TRANSMISSION_DOWNLOAD_DIRECTORY not set, no file streaming available|]
      Just path -> do
        Dir.doesDirectoryExist path >>= \case
          False -> pure $ Left [fmt|WHATCD_RESOLVER_TRANSMISSION_DOWNLOAD_DIRECTORY directory does not exist: {path}, no file streaming available|]
          True -> pure $ Right path

  let newAppT = do
        logInfo [fmt|Running with config: {showPretty pgConfig}|]
        logInfo [fmt|Connected to database at {db & TmpPg.toDataDirectory} on socket {db & TmpPg.toConnectionString}|]
        case transmissionDownloadDirectory of
          Left errmsg -> logInfo errmsg
          Right dir -> logInfo [fmt|Streaming torrent files from {dir}|]
        appT
  runReaderT
    newAppT.unAppT
    Context
      { tools = Tools {exiftool = tool.exiftool},
        transmissionDownloads =
          transmissionDownloadDirectory
            <&> ( \dir ->
                    t2
                      #downloadDirectory
                      dir
                      #staticFileEndpoint
                      "/files"
                )
            & hush,
        ..
      }
    `catch` ( \case
                AppExceptionPretty p -> throwM $ EscapedException (p & Pretty.prettyErrs)
                AppExceptionTree t -> throwM $ EscapedException (t & prettyErrorTree & textToString)
                AppExceptionEnc e -> throwM $ EscapedException (e & Enc.encToTextPrettyColored & textToString)
            )

-- | Just a silly wrapper so that correctly format any 'AppException' that would escape the runAppWith scope.
newtype EscapedException = EscapedException String
  deriving anyclass (Exception)

instance Show EscapedException where
  show (EscapedException s) = s

withTracer :: (Otel.Tracer -> IO c) -> IO c
withTracer f = do
  setDefaultEnv "OTEL_SERVICE_NAME" "whatcd-resolver"
  bracket
    -- Install the SDK, pulling configuration from the environment
    ( do
        (processors, opts) <- Otel.getTracerProviderInitializationOptions
        tp <-
          Otel.createTracerProvider
            processors
            -- workaround the attribute length bug https://github.com/iand675/hs-opentelemetry/issues/113
            ( opts
                { Otel.tracerProviderOptionsAttributeLimits =
                    opts.tracerProviderOptionsAttributeLimits
                      { Otel.attributeCountLimit = Just 65_000
                      }
                }
            )
        Otel.setGlobalTracerProvider tp
        pure tp
    )
    -- Ensure that any spans that haven't been exported yet are flushed
    Otel.shutdownTracerProvider
    -- Get a tracer so you can create spans
    (\tracerProvider -> f $ Otel.makeTracer tracerProvider "whatcd-resolver" Otel.tracerOptions)

setDefaultEnv :: String -> String -> IO ()
setDefaultEnv envName defaultValue = do
  Env.lookupEnv envName >>= \case
    Just _env -> pure ()
    Nothing -> Env.setEnv envName defaultValue

withDb :: (TmpPg.DB -> IO a) -> IO (Either TmpPg.StartError a)
withDb act = do
  dataDir <- Xdg.getXdgDirectory Xdg.XdgData "whatcd-resolver"
  let databaseDir = dataDir </> "database"
  let socketDir = dataDir </> "database-socket"
  Dir.createDirectoryIfMissing True socketDir
  initDbConfig <-
    Dir.doesDirectoryExist databaseDir >>= \case
      True -> pure TmpPg.Zlich
      False -> do
        putStderrLn [fmt|Database does not exist yet, creating in "{databaseDir}"|]
        Dir.createDirectoryIfMissing True databaseDir
        pure TmpPg.DontCare
  let cfg =
        mempty
          { TmpPg.dataDirectory = TmpPg.Permanent (databaseDir),
            TmpPg.socketDirectory = TmpPg.Permanent socketDir,
            TmpPg.port = pure $ Just 5431,
            TmpPg.initDbConfig,
            TmpPg.postgresConfigFile =
              [ ("shared_buffers", "2GB"),
                ("work_mem", "32MB"),
                ("effective_cache_size", "10GB"),
                ("maintenance_work_mem", "128MB"),
                ("wal_buffers", "512kB"),
                ("random_page_cost", "1.1")
              ]
          }
  TmpPg.withConfig cfg $ \db -> do
    -- print [fmt|data dir: {db & TmpPg.toDataDirectory}|]
    -- print [fmt|conn string: {db & TmpPg.toConnectionString}|]
    act db

data Settings = Settings
  { freelechTokensExhaustedAt :: Maybe UTCTime
  }
  deriving stock (Generic, Show)
  deriving anyclass (Json.FromJSON, Json.ToJSON)

instance Semigroup Settings where
  a <> b = Settings {freelechTokensExhaustedAt = a.freelechTokensExhaustedAt <|> b.freelechTokensExhaustedAt}

instance Monoid Settings where
  mempty = Settings {freelechTokensExhaustedAt = Nothing}

getSettings :: AppTransaction Settings
getSettings = inSpan' "Get Settings" $ \span -> do
  res <-
    foldRowsWithMonoid
      [sql|
    SELECT key, value
    FROM redacted.settings
  |]
      ()
      ( do
          key <- Dec.text
          Dec.jsonMay
            ( case key of
                "freelechTokensExhaustedAt" -> do
                  freelechTokensExhaustedAt <-
                    ( Field.toJsonParser $
                        Field.mapError singleError $
                          Field.jsonString >>> Field.utcTime
                      )
                  pure $
                    Settings
                      { freelechTokensExhaustedAt = Just freelechTokensExhaustedAt
                      }
                _ -> pure mempty
            )
            <&> fromMaybe mempty
      )
  lift $ addAttribute span "settings" (toOtelAttrGenericStruct res)
  pure res

writeSettings ::
  [T2 "key" Text "val" Json.Value] ->
  AppTransaction (Label "numberOfRowsAffected" Natural)
writeSettings settings = inSpan' "Write Settings" $ \span -> do
  addAttribute
    span
    "settings"
    ( toOtelJsonAttr $
        Enc.list
          (\s -> Enc.tuple2 Enc.text Enc.value (s.key, s.val))
          settings
    )
  execute
    [sql|
    INSERT INTO redacted.settings (key, value)
    SELECT * FROM UNNEST(?::text[], ?::jsonb[])
    ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value
  |]
    (settings & unzipPGArray @"key" @Text @"val" @Json.Value)

-- | Given a conduit that produces Html,
-- return a htmx html snippet which will regularly poll for new results in the conduit,
-- and a handler endpoint that returns the newest output when it happens.
conduitToHtmx ::
  (HasField "endpoint" opts Text, MonadUnliftIO m) =>
  opts ->
  -- | initial inner html
  Html ->
  ConduitT () Html m () ->
  m (m Html, HandlerResponse, Async.Async ())
conduitToHtmx opts init' conduit = do
  let htmlPolling inner =
        [hsx|
     <div hx-get={opts.endpoint} hx-trigger="every 1s" hx-swap="outerHTML">
        {inner :: Html}
     </div>
    |]
  currentHtml <- newIORef $! htmlPolling init'
  collectorHandle <- Async.async $ do
    liftIO $ putStderrLn "spawned async collector"
    lastVal <-
      conduit
        .| Conduit.mapMC
          ( \html -> do
              atomicWriteIORef currentHtml $! (htmlPolling html)
              pure html
          )
        .| Conduit.lastDefC init'
          & Conduit.runConduit
    -- when the original conduit finishes, we stop polling for updates.
    atomicWriteIORef currentHtml $! [hsx|<div>{lastVal}</div>|]

  let handler = Html $ \_span -> do
        -- TODO: can we use Etags here and return 304 instead?
        readIORef currentHtml

  pure (readIORef currentHtml, handler, collectorHandle)

testCounter ::
  (HasField "endpoint" opts Text, MonadUnliftIO m) =>
  opts ->
  m (m Html, HandlerResponse, Async ())
testCounter opts = conduitToHtmx opts [hsx|<p>0</p>|] counterConduit

counterConduit :: (MonadIO m) => ConduitT i Html m ()
counterConduit =
  Conduit.yieldMany [0 .. 100]
    .| Conduit.awaitForever
      ( \(i :: Int) -> do
          threadDelay 300_000
          Conduit.yield [hsx|<p>{i}</p>|]
      )

data HtmlIntegrity = HtmlIntegrity
  { -- | The name of the resource, for debugging purposes
    integrityName :: Text,
    -- | The URL of the resource content
    integrityUrl :: Text,
    -- | The integrity hash of the resource
    integrityHash :: Text,
    -- | The local url path to fetch the cached resource from the frontend
    localPath :: Text,
    -- | Whether there is a resource map at the URL + `.map`
    provideSourceMap :: Bool,
    -- | is @<link>@ or @<script>@ tag?
    isTag :: E2 "link" () "script" (),
    -- | ignore upstream content type
    ignoreUpstreamContentType :: Bool
  }

-- | Fetch a resource, calculate its integrity hash, and return a html @<link>@ snippet and a handler to return the resource.
prefetchResourceIntegrity :: HtmlIntegrity -> App (Html, (Arg "giveSourceMap" Bool) -> HandlerResponse)
prefetchResourceIntegrity dat = inSpan' [fmt|prefetching resource {dat.integrityName}|] $ \span -> do
  let x =
        dat.integrityUrl
          & Parse.runParse "Failed to parse URI" (textToURI >>> uriToHttpClientRequest)
          & unwrapErrorTree

  resp <- Http.httpBS x
  let !statusCode = resp & Http.responseStatus & (.statusCode)
  let !mContentType =
        resp
          & Http.responseHeaders
          & List.lookup "content-type"
          <&> parseContentType
          <&> (\(!ct, _mimeAttributes) -> ct)

  let !bodyStrict = resp & Http.responseBody
  let !bodyLength = bodyStrict & ByteString.length
  if
    | statusCode == 200 -> do
        let tagMatch prx1 val1 prx2 val2 =
              dat.isTag
                & caseE2
                  ( t2
                      prx1
                      (\() -> val1)
                      prx2
                      (\() -> val2)
                  )
        mSourceMap <-
          if
            | dat.provideSourceMap -> do
                inSpan' [fmt|Get Source Map for {dat.integrityName}|] $ \span' -> do
                  let sourceMapUrl = dat.integrityUrl <> ".map"
                  let x' =
                        sourceMapUrl
                          & Parse.runParse "Failed to parse URI" (textToURI >>> uriToHttpClientRequest)
                          & unwrapErrorTree
                  resp' <- Http.httpBS x'
                  let !statusCode' = resp' & Http.responseStatus & (.statusCode)
                  if
                    | statusCode' == 200 -> do
                        pure $ Just <$> resp' & Http.responseBody
                    -- if it does not exist, let’s 404 as well
                    | statusCode' == 404 -> do
                        pure Nothing
                    | otherwise -> do
                        appThrow span' $ AppExceptionPretty [[fmt|Failed to fetch source map, got status code {statusCode'}|]]
            | otherwise -> pure Nothing
        pure
          ( tagMatch
              #link
              [hsx|<link rel="stylesheet" href={dat.localPath} integrity={dat.integrityHash} crossorigin="anonymous">|]
              #script
              [hsx|<script src={dat.localPath} integrity={dat.integrityHash} crossorigin="anonymous"></script>|],
            \(Arg giveSourceMap) -> Plain $ do
              if
                | giveSourceMap,
                  Just sourceMap <- mSourceMap -> do
                    pure $
                      Wai.responseLBS
                        Http.ok200
                        [ ( "Content-Type",
                            "application/json"
                          ),
                          ("Content-Length", buildBytes intDecimalB (ByteString.length sourceMap))
                        ]
                        (toLazyBytes sourceMap)
                | giveSourceMap -> do
                    pure $ Wai.responseLBS Http.notFound404 [] ""
                | otherwise -> do
                    pure $
                      Wai.responseLBS
                        Http.ok200
                        [ ( "Content-Type",
                            (if dat.ignoreUpstreamContentType then mempty else mContentType)
                              & fromMaybe
                                ( tagMatch
                                    #script
                                    "text/javascript; charset=UTF-8"
                                    #link
                                    "text/css; charset=UTF-8"
                                )
                          ),
                          ("Content-Length", buildBytes intDecimalB bodyLength)
                        ]
                        (toLazyBytes $ bodyStrict)
          )
    | code <- statusCode -> appThrow span $ AppExceptionPretty [[fmt|Server returned an non-200 error code, code {code}:|], pretty resp]
