-- Route direct table access through the new effective-permission resolver.
drop policy if exists products_select_active_member on public.products;
drop policy if exists products_insert_inventory_staff on public.products;
drop policy if exists products_update_inventory_staff on public.products;
drop policy if exists products_delete_inventory_staff on public.products;
create policy products_select_permission on public.products for select to authenticated
using ((select private.has_business_permission(business_id,'products.view')));
create policy products_insert_permission on public.products for insert to authenticated
with check ((select private.has_business_permission(business_id,'products.manage')));
create policy products_update_permission on public.products for update to authenticated
using ((select private.has_business_permission(business_id,'products.manage')))
with check ((select private.has_business_permission(business_id,'products.manage')));
create policy products_delete_permission on public.products for delete to authenticated
using ((select private.has_business_permission(business_id,'products.manage')));

drop policy if exists categories_select_active_member on public.categories;
drop policy if exists categories_insert_inventory_staff on public.categories;
drop policy if exists categories_update_inventory_staff on public.categories;
drop policy if exists categories_delete_inventory_staff on public.categories;
create policy categories_select_permission on public.categories for select to authenticated
using ((select private.has_business_permission(business_id,'products.view')));
create policy categories_insert_permission on public.categories for insert to authenticated
with check ((select private.has_business_permission(business_id,'products.manage')));
create policy categories_update_permission on public.categories for update to authenticated
using ((select private.has_business_permission(business_id,'products.manage')))
with check ((select private.has_business_permission(business_id,'products.manage')));
create policy categories_delete_permission on public.categories for delete to authenticated
using ((select private.has_business_permission(business_id,'products.manage')));

drop policy if exists sales_select_active_member on public.sales;
create policy sales_select_permission on public.sales for select to authenticated
using ((select private.has_business_permission(business_id,'sales.view')));
drop policy if exists sale_items_select_active_member on public.sale_items;
create policy sale_items_select_permission on public.sale_items for select to authenticated
using ((select private.has_business_permission(business_id,'sales.view')));
drop policy if exists inventory_movements_select_active_member on public.inventory_movements;
create policy inventory_movements_select_permission on public.inventory_movements for select to authenticated
using ((select private.has_business_permission(business_id,'inventory.view')));

drop policy if exists customers_select_enabled_managers on public.customers;
create policy customers_select_permission on public.customers for select to authenticated
using ((select private.has_business_permission(business_id,'customers.view')));

drop policy if exists purchases_select_purchasing_staff on public.purchases;
create policy purchases_select_permission on public.purchases for select to authenticated
using ((select private.has_business_permission(business_id,'purchasing.view')));
drop policy if exists purchase_items_select_purchasing_staff on public.purchase_items;
create policy purchase_items_select_permission on public.purchase_items for select to authenticated
using ((select private.has_business_permission(business_id,'purchasing.view')));
drop policy if exists suppliers_select_purchasing_staff on public.suppliers;
create policy suppliers_select_permission on public.suppliers for select to authenticated
using ((select private.has_business_permission(business_id,'purchasing.view')));
drop policy if exists suppliers_insert_purchasing_managers on public.suppliers;
create policy suppliers_insert_permission on public.suppliers for insert to authenticated
with check ((select private.has_business_permission(business_id,'purchasing.manage')));
drop policy if exists suppliers_update_purchasing_managers on public.suppliers;
create policy suppliers_update_permission on public.suppliers for update to authenticated
using ((select private.has_business_permission(business_id,'purchasing.manage')))
with check ((select private.has_business_permission(business_id,'purchasing.manage')));
drop policy if exists supplier_products_select_purchasing_staff on public.supplier_products;
create policy supplier_products_select_permission on public.supplier_products for select to authenticated
using ((select private.has_business_permission(business_id,'purchasing.view')));
drop policy if exists supplier_products_insert_purchasing_managers on public.supplier_products;
create policy supplier_products_insert_permission on public.supplier_products for insert to authenticated
with check ((select private.has_business_permission(business_id,'purchasing.manage')));
drop policy if exists supplier_products_update_purchasing_managers on public.supplier_products;
create policy supplier_products_update_permission on public.supplier_products for update to authenticated
using ((select private.has_business_permission(business_id,'purchasing.manage')))
with check ((select private.has_business_permission(business_id,'purchasing.manage')));
drop policy if exists supplier_products_delete_purchasing_managers on public.supplier_products;
create policy supplier_products_delete_permission on public.supplier_products for delete to authenticated
using ((select private.has_business_permission(business_id,'purchasing.manage')));

drop policy if exists expenses_select_finance on public.expenses;
create policy expenses_select_permission on public.expenses for select to authenticated
using ((select private.has_business_permission(business_id,'finance.view')));
drop policy if exists expense_categories_select_finance on public.expense_categories;
create policy expense_categories_select_permission on public.expense_categories for select to authenticated
using ((select private.has_business_permission(business_id,'finance.view')));
drop policy if exists expense_categories_insert_finance on public.expense_categories;
create policy expense_categories_insert_permission on public.expense_categories for insert to authenticated
with check ((select private.has_business_permission(business_id,'finance.manage')) and not is_system);
drop policy if exists expense_categories_update_finance on public.expense_categories;
create policy expense_categories_update_permission on public.expense_categories for update to authenticated
using ((select private.has_business_permission(business_id,'finance.manage')) and not is_system)
with check ((select private.has_business_permission(business_id,'finance.manage')) and not is_system);
