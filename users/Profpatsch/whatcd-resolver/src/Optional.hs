module Optional where

import Builder
import GHC.Records (getField)
import MyPrelude

newtype Optional a = OptionalInternal (Maybe a)
  deriving newtype (Functor)

mkOptional :: a -> Optional a
mkOptional defaultValue = OptionalInternal $ Just defaultValue

defaults :: Optional a
defaults = OptionalInternal Nothing

optionalB :: (forall x. BytesBuilder x) -> BytesBuilder a -> BytesBuilder (Optional a)
optionalB (BytesBuilder x) (BytesBuilder a) = BytesBuilder $ (\opt -> (fmap a opt).withDefault (x absurd))

instance HasField "withDefault" (Optional a) (a -> a) where
  getField (OptionalInternal m) defaultValue = case m of
    Nothing -> defaultValue
    Just a -> a
