import 'dart:async';
import 'dart:io';

import 'package:busybooks/src/library/data/library_store.dart';
import 'package:busybooks/src/library/domain/book_edit.dart';

import 'forwarding_store.dart';

class AnnotationStoreGate extends ForwardingStore {
  AnnotationStoreGate(super.inner);
  bool fail = false, failDelete = false, failPut = false;
  bool failAfterProceed = false;
  Completer<void>? entered, proceed;
  Completer<void>? putEntered, putProceed;
  final calls = <Type>[];
  final successfulPuts = <Object?>[];
  bool failBook = false, failAppearance = false;
  bool failPosition = false;
  Completer<void>? appearanceEntered, appearanceProceed;
  Completer<void>? bookEntered, bookProceed;
  @override
  Future<T> execute<T>(StoreRequest<T> request) async {
    calls.add(request.runtimeType);
    if (request case SaveReading(position: != null) when failPosition) {
      throw const FileSystemException('Injected position failure');
    }
    if (request case UpdateBook(edit: BookAppearance())) {
      if (appearanceEntered?.isCompleted == false) {
        appearanceEntered!.complete();
      }
      if (appearanceProceed != null) await appearanceProceed!.future;
      if (failAppearance) {
        throw const FileSystemException('Injected appearance write failure');
      }
    }
    if (request is LoadBook) {
      if (bookEntered != null && !bookEntered!.isCompleted) {
        bookEntered!.complete();
      }
      if (bookProceed != null) await bookProceed!.future;
      if (failBook) {
        throw const FileSystemException('Injected book-data failure');
      }
    }
    if (request is InsertAnnotation) {
      if (putEntered != null && !putEntered!.isCompleted) {
        putEntered!.complete();
      }
      if (putProceed != null) await putProceed!.future;
      if (failPut) {
        throw const FileSystemException('Injected insertion failure');
      }
    }
    if (request is DeleteAnnotation && failDelete) {
      throw const FileSystemException('Injected delete failure');
    }
    if (request is UpdateAnnotation) {
      if (fail) throw const FileSystemException('Injected full database');
      if (entered != null && !entered!.isCompleted) entered!.complete();
      if (proceed != null) await proceed!.future;
      if (failAfterProceed) {
        throw const FileSystemException('Injected delayed update failure');
      }
    }
    final result = await super.execute(request);
    if (request case InsertAnnotation(:final annotation)) {
      successfulPuts.add(annotation);
    }
    return result;
  }
}
