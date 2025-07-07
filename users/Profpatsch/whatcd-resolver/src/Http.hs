{-# LANGUAGE QuasiQuotes #-}
{-# OPTIONS_GHC -Wno-orphans #-}

module Http
  ( textToURI,
    uriToHttpClientRequest,
    RequestOptions (..),
    mkRequestOptions,
    httpJson,
    requestOptionsToXhCommand,
    executeRequestOptions,
    Http.httpBS,
    Http.Request,
    Http.setRequestMethod,
    Http.setQueryString,
    Http.setRequestBodyLBS,
    Http.setRequestHeader,
    Http.getResponseStatus,
    Http.getResponseHeader,
    Http.getResponseHeaders,
    Http.getResponseBody,
  )
where

import AppT
import Control.Exception (Exception (..), SomeException)
import Control.Monad.Catch.Pure (runCatch)
import Data.Aeson qualified as Json
import Data.Aeson.BetterErrors qualified as Json
import Data.ByteString qualified as ByteString
import Data.CaseInsensitive (CI (original))
import Data.Char qualified as Char
import Data.Error.Tree
import Data.List qualified as List
import Data.List.NonEmpty qualified as NonEmpty
import Data.Ord (clamp)
import Data.Text qualified as Text
import Data.Text.Punycode qualified as Punycode
import FieldParser (FieldParser' (..))
import FieldParser qualified as Field
import Json qualified
import Json.Enc qualified as Enc
import Label
import MyPrelude
import Network.HTTP.Client
import Network.HTTP.Client qualified as Http
import Network.HTTP.Simple qualified as Http
import Network.HTTP.Types.Status (Status (..))
import Network.HTTP.Types.URI qualified as URI
import Network.URI (URI, parseURI)
import Network.Wai.Parse qualified as Wai
import Optional
import Parse (Parse)
import Parse qualified
import Pretty
import UnliftIO.Concurrent (threadDelay)
import Prelude hiding (span)

-- | Make sure we can parse the given Text into an URI.
textToURI :: Parse Text URI
textToURI =
  Parse.fieldParser
    ( FieldParser $ \text ->
        text
          & textToString
          & Network.URI.parseURI
          & annotate [fmt|Cannot parse this as a URL: "{text}"|]
    )

-- | Make sure we can parse the given URI into a Request.
--
-- This tries to work around the horrible, horrible interface in Http.Client.
uriToHttpClientRequest :: Parse URI Http.Request
uriToHttpClientRequest =
  Parse.mkParseNoContext
    ( \url ->
        (url & Http.requestFromURI)
          & runCatch
          & first (checkException @Http.HttpException)
          & \case
            Left (Right (Http.InvalidUrlException urlText reason)) ->
              Left [fmt|Unable to set the url "{urlText}" as request URL, reason: {reason}|]
            Left (Right exc@(Http.HttpExceptionRequest _ _)) ->
              Left [fmt|Weird! Should not get a HttpExceptionRequest when parsing an URL (bad library design), was {exc & displayException}|]
            Left (Left someExc) ->
              Left [fmt|Weird! Should not get anyhting but a HttpException when parsing an URL (bad library design), was {someExc & displayException}|]
            Right req -> pure req
    )
  where
    checkException :: (Exception b) => SomeException -> Either SomeException b
    checkException some = case fromException some of
      Nothing -> Left some
      Just e -> Right e

-- | HTTP request options that can be printed and converted to executable bash commands.
-- This is a printable alternative to the opaque Http.Request type.
data RequestOptions = RequestOptions
  { -- | HTTP method (GET, POST, etc.)
    method :: ByteString,
    -- | Host name (e.g. "redacted.sh")
    host :: Text,
    -- | Port number (defaults to 80 for HTTP, 443 for HTTPS)
    port :: Optional Int,
    -- | Path segments (e.g. ["api", "v1", "user"] becomes "/api/v1/user")
    path :: Optional [Text],
    -- | Query parameters (e.g. [("action", Just "browse"), ("format", Just "json")])
    queryParams :: Optional [(ByteString, Maybe ByteString)],
    -- | HTTP headers
    headers :: Optional [Http.Header],
    -- | Use plain HTTP instead of HTTPS (defaults to False)
    usePlainHttp :: Optional Bool
  }

mkRequestOptions :: (HasField "method" r ByteString, HasField "host" r Text) => r -> RequestOptions
mkRequestOptions opts =
  RequestOptions
    { method = opts.method,
      port = defaults,
      host = opts.host,
      path = defaults,
      queryParams = defaults,
      headers = defaults,
      usePlainHttp = defaults
    }

httpJson ::
  ( MonadThrow m,
    MonadOtel m
  ) =>
  (Optional (Label "contentType" ByteString)) ->
  Json.Parse ErrorTree b ->
  RequestOptions ->
  m b
httpJson opts parser reqOpts = inSpan' "HTTP Request (JSON)" $ \span -> do
  let opts' = opts.withDefault (label @"contentType" "application/json")
  let go =
        executeRequestOptions reqOpts Nothing
          >>= ( \resp -> do
                  let statusCode = resp & Http.responseStatus & (.statusCode)
                      contentType =
                        resp
                          & Http.responseHeaders
                          & List.lookup "content-type"
                          <&> Wai.parseContentType
                          <&> (\(ct, _mimeAttributes) -> ct)
                  if
                    | statusCode == 200,
                      Just ct <- contentType,
                      ct == opts'.contentType ->
                        pure $ Right $ (resp & Http.responseBody)
                    | statusCode == 200,
                      Just otherType <- contentType ->
                        pure $ Left [fmt|Server returned a non-json body, with content-type "{otherType}"|]
                    | statusCode == 200,
                      Nothing <- contentType ->
                        pure $ Left [fmt|Server returned a body with unspecified content type|]
                    | statusCode == 429 -> do
                        let retryAfter =
                              resp
                                & Http.getResponseHeader "Retry-After"
                                & nonEmpty
                                >>= ( NonEmpty.head
                                        >>> Field.runFieldParser
                                          ( Field.utf8
                                              >>> (Field.decimalNatural <&> toInteger)
                                              >>> (Field.bounded @Int "Int" <&> clamp @Int (0, 10))
                                          )
                                        >>> hush
                                    )
                                  & fromMaybe 2
                        inSpan' "HTTP Request (JSON) - Rate Limited" $ \span' -> do
                          addAttribute span' "request.response.status" statusCode
                          addAttribute span' "request.response.retry-after" retryAfter
                          threadDelay (retryAfter * 1_000_000)
                          go
                    | code <- statusCode -> pure $ Left $ AppExceptionPretty [[fmt|Server returned an non-200 error code, code {code}:|], pretty resp]
              )
  go
    >>= orAppThrow span
    >>= \body -> do
      val <-
        Json.eitherDecodeStrict body
          & first (\err -> AppExceptionTree $ nestedError "HTTP response was not valid JSON" (err & stringToText & newError & singleError))
          & orAppThrow span

      let res = Json.parseValue parser val
      case res of
        Left e -> do
          let err = Json.jsonParseErrorToErrorTreeValCtx val e
          appThrow
            span
            ( AppExceptionEnc $
                Enc.tuple3
                  Enc.text
                  Enc.enc
                  (Enc.nullOr Enc.value)
                  ("Could not parse HTTP response", err.errorMessage, err.valueAtErrorPath)
            )
        Right a -> pure a

optsHost :: RequestOptions -> ByteString
optsHost opts =
  if opts.host & Text.isAscii
    then opts.host & textToBytesUtf8
    else opts.host & Punycode.encode

optsUsePlainHttp :: RequestOptions -> Bool
optsUsePlainHttp opts = opts.usePlainHttp.withDefault False

optsPort :: RequestOptions -> Int
optsPort opts = opts.port.withDefault (if opts & optsUsePlainHttp then 80 else 443)

optsPath :: RequestOptions -> ByteString
optsPath opts = opts.path.withDefault [] & Text.intercalate "/" & ("/" <>) & textToBytesUtf8

optsHeaders :: RequestOptions -> [Http.Header]
optsHeaders opts = opts.headers.withDefault []

optsQueryParams :: RequestOptions -> [(ByteString, Maybe ByteString)]
optsQueryParams opts = opts.queryParams.withDefault []

-- | General version that handles both GET and POST requests
requestOptionsToXhCommand :: RequestOptions -> Maybe Enc.Enc -> Text
requestOptionsToXhCommand opts mVal = do
  let protocol = if opts & optsUsePlainHttp then "http" :: Text else "https"
  let baseUrl = [fmt|{protocol}://{opts & optsHost}:{opts & optsPort}{opts & optsPath}|]
  let queryString = case opts & optsQueryParams of
        [] -> ""
        params -> "?" <> (params & map encodeParam & Text.intercalate "&")
  let url = baseUrl <> queryString
  let headers = opts & optsHeaders <&> \(hdr, v) -> hdr.original <> ":" <> v
  let method = opts.method & bytesToTextUtf8Lenient

  prettyArgsForBash $
    mconcat
      [ ["xh", method, url],
        headers <&> bytesToTextUtf8Lenient,
        case mVal of
          Just val -> ["--raw", val & Enc.encToBytesUtf8 & bytesToTextUtf8Lenient]
          Nothing -> []
      ]
  where
    encodeParam (key, mValue) = case mValue of
      Just value ->
        bytesToTextUtf8Lenient (URI.urlEncode True key) <> "=" <> bytesToTextUtf8Lenient (URI.urlEncode True value)
      Nothing ->
        bytesToTextUtf8Lenient (URI.urlEncode True key)

-- | Pretty print a command line in a way that can be copied to bash.
prettyArgsForBash :: [Text] -> Text
prettyArgsForBash = Text.intercalate " " . map simpleBashEscape

-- | Simple escaping for bash words. If they contain anything that’s not ascii chars
-- and a bunch of often-used special characters, put the word in single quotes.
simpleBashEscape :: Text -> Text
simpleBashEscape t = do
  case Text.find (not . isSimple) t of
    Just _ -> escapeSingleQuote t
    Nothing -> t
  where
    -- any word that is just ascii characters is simple (no spaces or control characters)
    -- or contains a few often-used characters like - or .
    isSimple c =
      Char.isAsciiLower c
        || Char.isAsciiUpper c
        || Char.isDigit c
        -- These are benign, bash will not interpret them as special characters.
        || List.elem c ['-', '.', ':', '/']
    -- Put the word in single quotes
    -- If there is a single quote in the word,
    -- close the single quoted word, add a single quote, open the word again
    escapeSingleQuote t' = "'" <> Text.replace "'" "'\\''" t' <> "'"

-- | Execute an HTTP request from RequestOptions with OpenTelemetry tracing and bash command
executeRequestOptions ::
  (MonadOtel m) =>
  RequestOptions ->
  Maybe Enc.Enc ->
  m (Http.Response ByteString)
executeRequestOptions opts mVal = inSpan'
  [fmt|HTTP {opts.method & bytesToTextUtf8Lenient} {opts.host}|]
  $ \span -> do
    addAttribute span "http.method" (opts.method & bytesToTextUtf8Lenient)
    addAttribute
      span
      "http.url"
      ( let protocol = if opts & optsUsePlainHttp then "http" :: Text else "https"
            baseUrl = [fmt|{protocol}://{opts & optsHost}:{opts & optsPort}{opts & optsPath}|]
            queryString = case opts & optsQueryParams of
              [] -> ""
              params -> "?" <> (params & map encodeParam & Text.intercalate "&")
         in baseUrl <> queryString
      )
    addAttribute span "http.request.host" opts.host
    addAttribute span "http.request.scheme" (if opts & optsUsePlainHttp then "http" :: Text else "https")
    addAttribute span "http.request.bash_command" (requestOptionsToXhCommand opts mVal)
    let req = buildHttpRequest opts mVal
    resp <- Http.httpBS req
    let statusCode = resp & Http.responseStatus & (.statusCode)
    let statusMessage = resp & Http.responseStatus & (.statusMessage) & bytesToTextUtf8Lenient
    addAttribute span "http.response.status_code" statusCode
    addAttribute span "http.response.status_text" statusMessage
    addAttribute span "http.response.body_size" (resp & Http.responseBody & ByteString.length)
    pure resp
  where
    encodeParam (key, mValue) = case mValue of
      Just value ->
        bytesToTextUtf8Lenient (URI.urlEncode True key) <> "=" <> bytesToTextUtf8Lenient (URI.urlEncode True value)
      Nothing ->
        bytesToTextUtf8Lenient (URI.urlEncode True key)
    buildHttpRequest :: RequestOptions -> Maybe Enc.Enc -> Http.Request
    buildHttpRequest opts' mVal' =
      let baseReq =
            defaultRequest {secure = not (opts' & optsUsePlainHttp)}
              & Http.setRequestHost (opts' & optsHost)
              & Http.setRequestPort (opts' & optsPort)
              & Http.setRequestPath (opts' & optsPath)
              & Http.setRequestHeaders (opts' & optsHeaders)
              & Http.setRequestMethod opts'.method
              & Http.setQueryString (opts' & optsQueryParams)
       in case mVal' of
            Just val -> Http.setRequestBodyLBS (Enc.encToBytesUtf8Lazy val) baseReq
            Nothing -> baseReq
