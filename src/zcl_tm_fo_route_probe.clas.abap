CLASS zcl_tm_fo_route_probe DEFINITION
  PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
ENDCLASS.

CLASS zcl_tm_fo_route_probe IMPLEMENTATION.
  METHOD if_oo_adt_classrun~main.
    CONSTANTS fo_uuid TYPE i_freightordertp-TransportationOrderUUID
      VALUE '42010AEF822F1FD1BA986236031848F3'.
    IF fo_uuid IS INITIAL.
      out->write( 'Set FO_UUID to the freight order UUID from the processing run.' ).
      RETURN.
    ENDIF.

    TRY.
      out->write( |Runtime user: { cl_abap_context_info=>get_user_technical_name( ) }; client: { sy-mandt }; freight order UUID: { fo_uuid }.| ).
      READ ENTITIES OF i_freightordertp
        ENTITY FreightOrder
        ALL FIELDS
        WITH VALUE #( ( TransportationOrderUUID = fo_uuid ) )
        RESULT DATA(headers)
        FAILED DATA(header_failed)
        REPORTED DATA(header_reported).
      out->write( data = headers name = 'FREIGHT_ORDER_HEADER' ).
      out->write( data = header_failed name = 'HEADER_FAILED' ).
      LOOP AT header_reported-FreightOrder INTO DATA(header_message).
        IF header_message-%msg IS BOUND.
          out->write( header_message-%msg->if_message~get_text( ) ).
        ENDIF.
      ENDLOOP.
      IF header_failed IS NOT INITIAL OR lines( headers ) <> 1.
        ROLLBACK ENTITIES.
        RETURN.
      ENDIF.

      READ ENTITIES OF i_freightordertp
        ENTITY FreightOrder BY \_FreightOrderStop
        ALL FIELDS
        WITH VALUE #( ( %tky = headers[ 1 ]-%tky ) )
        RESULT DATA(stops)
        FAILED DATA(stop_failed)
        REPORTED DATA(stop_reported).
      SORT stops BY TranspOrdStopSequencePosition.
      out->write( data = stops name = 'ROUTE_STOPS_IN_SEQUENCE' ).
      out->write( data = stop_failed name = 'STOP_FAILED' ).
      LOOP AT stop_reported-FreightOrder INTO DATA(stop_message).
        IF stop_message-%msg IS BOUND.
          out->write( stop_message-%msg->if_message~get_text( ) ).
        ENDIF.
      ENDLOOP.

      READ ENTITIES OF i_freightordertp
        ENTITY FreightOrder BY \_FreightOrderItem
        ALL FIELDS
        WITH VALUE #( ( %tky = headers[ 1 ]-%tky ) )
        RESULT DATA(items)
        FAILED DATA(item_failed)
        REPORTED DATA(item_reported).
      out->write( data = items name = 'FREIGHT_ORDER_ITEMS' ).
      out->write( data = item_failed name = 'ITEM_FAILED' ).
      LOOP AT item_reported-FreightOrder INTO DATA(item_message).
        IF item_message-%msg IS BOUND.
          out->write( item_message-%msg->if_message~get_text( ) ).
        ENDIF.
      ENDLOOP.

      READ ENTITIES OF i_freightordertp
        ENTITY FreightOrder BY \_FreightOrderDocumentReference
        ALL FIELDS
        WITH VALUE #( ( %tky = headers[ 1 ]-%tky ) )
        RESULT DATA(header_refs)
        FAILED DATA(header_ref_failed)
        REPORTED DATA(header_ref_reported).
      out->write( data = header_refs name = 'HEADER_DOCUMENT_REFERENCES' ).
      out->write( data = header_ref_failed name = 'HEADER_REFERENCE_FAILED' ).
      LOOP AT header_ref_reported-FreightOrder INTO DATA(header_ref_message).
        IF header_ref_message-%msg IS BOUND.
          out->write( header_ref_message-%msg->if_message~get_text( ) ).
        ENDIF.
      ENDLOOP.

      IF items IS NOT INITIAL.
        READ ENTITIES OF i_freightordertp
          ENTITY FreightOrderItem BY \_FreightOrderItemDocRef
          ALL FIELDS
          WITH CORRESPONDING #( items )
          RESULT DATA(item_refs)
          FAILED DATA(item_ref_failed)
          REPORTED DATA(item_ref_reported).
        out->write( data = item_refs name = 'ITEM_DOCUMENT_REFERENCES' ).
        out->write( data = item_ref_failed name = 'ITEM_REFERENCE_FAILED' ).
        LOOP AT item_ref_reported-FreightOrderItem INTO DATA(item_ref_message).
          IF item_ref_message-%msg IS BOUND.
            out->write( item_ref_message-%msg->if_message~get_text( ) ).
          ENDIF.
        ENDLOOP.
      ENDIF.
      "Inspect active warehouse orders using the C1-released CDS views.
      "No visible row does not prove that the delivery is inventory-managed.
      DATA freight_order_id TYPE i_freightordertp-TransportationOrder.
      freight_order_id = headers[ 1 ]-TransportationOrder.
      DATA freight_order_id_external TYPE i_ewm_outbdelivorderheadertp-FreightOrder.
      freight_order_id_external = |{ freight_order_id ALPHA = OUT }|.
      SELECT EWMWarehouse, EWMOutboundDeliveryOrder, OutboundDeliveryOrderUUID,
             OutboundDelivery, BusinessSystemName, FreightOrder
        FROM i_ewm_outbdelivorderheadertp
        WHERE FreightOrder = @freight_order_id
           OR FreightOrder = @freight_order_id_external
        INTO TABLE @DATA(warehouse_orders).
      out->write( data = warehouse_orders name = 'WAREHOUSE_ORDERS_FOR_FREIGHT_ORDER' ).
      IF warehouse_orders IS NOT INITIAL.
        SELECT EWMWarehouse, EWMOutboundDeliveryOrder, EWMOutboundDeliveryOrderItem,
               OutboundDelivery, OutboundDeliveryItem, GoodsIssueStatus,
               PickingStatus, PlannedPickingStatus, LoadingStatus,
               CompletionStatus, EWMGoodsIssueAndDistrStatus
          FROM i_ewm_outbdelivorderitemtp
          FOR ALL ENTRIES IN @warehouse_orders
          WHERE EWMWarehouse = @warehouse_orders-EWMWarehouse
            AND EWMOutboundDeliveryOrder = @warehouse_orders-EWMOutboundDeliveryOrder
          INTO TABLE @DATA(warehouse_items).
        out->write( data = warehouse_items name = 'WAREHOUSE_ITEMS_AND_STATUSES' ).
      ELSE.
        out->write( 'No visible warehouse orders matched. Verify FO number mapping and authorization; do not infer IM classification.' ).
      ENDIF.
      ROLLBACK ENTITIES.
      out->write( 'Read-only route inspection completed. No events or goods issue were posted.' ).
      out->write( 'Document references alone are not a verified complete outbound delivery list.' ).
    CATCH cx_root INTO DATA(error).
      ROLLBACK ENTITIES.
      out->write( |Read-only route inspection failed: { error->get_text( ) }| ).
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

