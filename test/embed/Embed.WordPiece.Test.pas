{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: tokenizer_tests
notes:
  - these tests use a local miniature vocabulary and do not load a model
---
}
unit Embed.WordPiece.Test;

{$mode delphi}{$H+}
{$codepage utf8}

interface

uses
  Classes, SysUtils, fpcunit, testregistry, Opc.Text.TokenSpans,
  Opc.Embed.WordPiece;

type
  TWordPieceTokenizerTests = class(TTestCase)
  private
    FVocabularyPath: string;
    function CreateTokenizer(ADoBasicTokenize: Boolean = True;
      ACleanText: Boolean = True; ADoLowerCase: Boolean = True;
      AStripAccents: Boolean = True; ASplitOnPunctuation: Boolean = True;
      ATokenizeChineseChars: Boolean = True): TWordPieceTokenizer;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure SplitsWordsAndPunctuationWithSourceSpans;
    procedure GreedyWordPieceUsesContinuationPrefix;
    procedure LowercasesAndStripsAccentsWithOriginalSpan;
    procedure PreservesContextualFinalSigma;
    procedure SplitsCjkCharacters;
    procedure HonorsProfileNormalizationAndSplitFlags;
  end;

implementation

uses
  Opc.Core.Hash, Opc.Core.Errors;

const
  VocabText: UTF8String = '[PAD]'#10 + '[UNK]'#10 + '[CLS]'#10 + '[SEP]'#10 +
    '[MASK]'#10 + 'hello'#10 + 'world'#10 + '##s'#10 + ','#10 +
    '!'#10 + 'i'#10 + 'cafe'#10 + 'ος'#10 + '中'#10 + '国'#10 +
    'HELLO'#10 + 'hello,'#10;

procedure TWordPieceTokenizerTests.SetUp;
var
  Stream: TFileStream;
begin
  inherited SetUp;
  FVocabularyPath := '/tmp/opc-wordpiece-' + IntToStr(GetTickCount64) + '.txt';
  Stream := TFileStream.Create(FVocabularyPath, fmCreate);
  try
    Stream.WriteBuffer(VocabText[1], Length(VocabText));
  finally
    Stream.Free;
  end;
end;

procedure TWordPieceTokenizerTests.TearDown;
begin
  if FileExists(FVocabularyPath) then DeleteFile(FVocabularyPath);
  inherited TearDown;
end;

function TWordPieceTokenizerTests.CreateTokenizer(ADoBasicTokenize,
  ACleanText, ADoLowerCase, AStripAccents, ASplitOnPunctuation,
  ATokenizeChineseChars: Boolean): TWordPieceTokenizer;
var
  Stream: TFileStream;
  Data: TBytes;
  Digest: TSha256Bytes;
begin
  Stream := TFileStream.Create(FVocabularyPath, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Data, Stream.Size);
    if Length(Data) > 0 then Stream.ReadBuffer(Data[0], Length(Data));
  finally
    Stream.Free;
  end;
  Digest := Sha256Bytes(Data);
  Result := TWordPieceTokenizer.Create(FVocabularyPath, DigestToHex(Digest),
    ADoBasicTokenize, ACleanText, ADoLowerCase, AStripAccents,
    ASplitOnPunctuation, ATokenizeChineseChars);
end;

procedure TWordPieceTokenizerTests.SplitsWordsAndPunctuationWithSourceSpans;
var
  Tokenizer: TWordPieceTokenizer;
  Tokens: TOpcWordPieceResult;
begin
  Tokenizer := CreateTokenizer;
  try
    Tokens := Tokenizer.Tokenize('Hello, world!');
    AssertEquals(4, Length(Tokens.TokenIDs));
    AssertEquals(5, Tokens.TokenIDs[0]);
    AssertEquals(8, Tokens.TokenIDs[1]);
    AssertEquals(6, Tokens.TokenIDs[2]);
    AssertEquals(9, Tokens.TokenIDs[3]);
    AssertEquals(0, Tokens.Spans[0].StartByte);
    AssertEquals(5, Tokens.Spans[0].EndByte);
    AssertEquals(5, Tokens.Spans[1].StartByte);
    AssertEquals(6, Tokens.Spans[1].EndByte);
    AssertEquals(7, Tokens.Spans[2].StartByte);
    AssertEquals(12, Tokens.Spans[2].EndByte);
    AssertEquals(12, Tokens.Spans[3].StartByte);
    AssertEquals(13, Tokens.Spans[3].EndByte);
  finally
    Tokenizer.Free;
  end;
end;

procedure TWordPieceTokenizerTests.GreedyWordPieceUsesContinuationPrefix;
var
  Tokenizer: TWordPieceTokenizer;
  Tokens: TOpcWordPieceResult;
begin
  Tokenizer := CreateTokenizer;
  try
    Tokens := Tokenizer.Tokenize('Hellos');
    AssertEquals(2, Length(Tokens.TokenIDs));
    AssertEquals(5, Tokens.TokenIDs[0]);
    AssertEquals(7, Tokens.TokenIDs[1]);
    AssertEquals(0, Tokens.Spans[0].StartByte);
    AssertEquals(5, Tokens.Spans[0].EndByte);
    AssertEquals(5, Tokens.Spans[1].StartByte);
    AssertEquals(6, Tokens.Spans[1].EndByte);
  finally
    Tokenizer.Free;
  end;
end;

procedure TWordPieceTokenizerTests.LowercasesAndStripsAccentsWithOriginalSpan;
var
  Tokenizer: TWordPieceTokenizer;
  Tokens: TOpcWordPieceResult;
begin
  Tokenizer := CreateTokenizer;
  try
    Tokens := Tokenizer.Tokenize('CAFÉ');
    AssertEquals(1, Length(Tokens.TokenIDs));
    AssertEquals(11, Tokens.TokenIDs[0]);
    AssertEquals(0, Tokens.Spans[0].StartByte);
    AssertEquals(5, Tokens.Spans[0].EndByte);
    Tokens := Tokenizer.Tokenize('İ');
    AssertEquals(1, Length(Tokens.TokenIDs));
    AssertEquals(10, Tokens.TokenIDs[0]);
    AssertEquals(0, Tokens.Spans[0].StartByte);
    AssertEquals(2, Tokens.Spans[0].EndByte);
  finally
    Tokenizer.Free;
  end;
end;

procedure TWordPieceTokenizerTests.PreservesContextualFinalSigma;
var
  Tokenizer: TWordPieceTokenizer;
  Tokens: TOpcWordPieceResult;
begin
  Tokenizer := CreateTokenizer;
  try
    Tokens := Tokenizer.Tokenize('ΟΣ');
    AssertEquals(1, Length(Tokens.TokenIDs));
    AssertEquals(12, Tokens.TokenIDs[0]);
  finally
    Tokenizer.Free;
  end;
end;

procedure TWordPieceTokenizerTests.SplitsCjkCharacters;
var
  Tokenizer: TWordPieceTokenizer;
  Tokens: TOpcWordPieceResult;
begin
  Tokenizer := CreateTokenizer;
  try
    Tokens := Tokenizer.Tokenize('中国');
    AssertEquals(2, Length(Tokens.TokenIDs));
    AssertEquals(13, Tokens.TokenIDs[0]);
    AssertEquals(14, Tokens.TokenIDs[1]);
    AssertEquals(0, Tokens.Spans[0].StartByte);
    AssertEquals(3, Tokens.Spans[0].EndByte);
    AssertEquals(3, Tokens.Spans[1].StartByte);
    AssertEquals(6, Tokens.Spans[1].EndByte);
  finally
    Tokenizer.Free;
  end;
end;

procedure TWordPieceTokenizerTests.HonorsProfileNormalizationAndSplitFlags;
var
  Tokenizer: TWordPieceTokenizer;
  Tokens: TOpcWordPieceResult;
begin
  Tokenizer := CreateTokenizer(True, True, False, True, True, True);
  try
    Tokens := Tokenizer.Tokenize('HELLO');
    AssertEquals(1, Length(Tokens.TokenIDs));
    AssertEquals(15, Tokens.TokenIDs[0]);
  finally
    Tokenizer.Free;
  end;
  Tokenizer := CreateTokenizer(True, True, True, True, False, False);
  try
    Tokens := Tokenizer.Tokenize('hello,');
    AssertEquals(1, Length(Tokens.TokenIDs));
    AssertEquals(16, Tokens.TokenIDs[0]);
    Tokens := Tokenizer.Tokenize('中国');
    AssertEquals(2, Length(Tokens.TokenIDs));
    AssertEquals(13, Tokens.TokenIDs[0]);
    AssertEquals(1, Tokens.TokenIDs[1]);
  finally
    Tokenizer.Free;
  end;
end;

initialization
  RegisterTest(TWordPieceTokenizerTests);

end.
